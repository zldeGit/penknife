import Foundation
import os

/// AI 的一次回答。
struct AIResponse: Sendable {
    var text: String
    /// 回答之外要顺带告诉用户的一句话；没有就是 nil。
    var note: String?
}

/// 一次要发给 AI 的内容。
struct AIRequest: Sendable {
    /// 交给 AI 的要求。
    var prompt: String
    /// 要处理的文字；没有就不带。
    var text: String?
    /// 要处理的图片；没有就不带。
    var imageData: Data?
    /// 图片的格式，例如 image/png、image/jpeg。
    var imageMIMEType = "image/png"
}

enum AIError: LocalizedError {
    case notConfigured
    case badURL(String)
    case http(status: Int, body: String)
    case unexpectedResponse(String)
    /// 还没说“结束”，连接就断了。
    case interrupted
    /// 服务说回答没写完就停了，例如到了长度上限。参数是服务给的原因。
    case cutOff(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            String(localized: "还没有配置 AI 接口。请打开 Penknife 的“AI 助手”页，填写接口地址、模型和密钥。")
        case .badURL(let url):
            String(localized: "接口地址不对：\(url)")
        case .http(let status, let body):
            String(localized: "接口返回了错误（状态码 \(status)）：\(body)")
        case .unexpectedResponse(let body):
            String(localized: "接口返回的内容看不懂：\(body)")
        case .interrupted:
            String(localized: "服务提前断开了连接")
        case .cutOff(let reason):
            String(localized: "服务没有写完就停了（\(reason)），可能是内容太长")
        }
    }
}

/// 按 OpenAI 的"聊天补全"接口格式调用 AI：向 `接口地址/chat/completions` 发一个请求。
/// 给了 onPartial 时请服务边生成边发，陆续把已经收到的文字交出去；服务不支持时自动退回等完整回答。
///
/// 这个格式是凭通行做法写的，没有对着具体某一家服务核对过；出错时会把状态码和返回内容原样显示出来，方便对照。
enum AIClient {
    /// 已经知道"不接受某一档思考等级"的服务和模型。记下来是为了后面的请求不再白白多试一次。只记在内存里，重启后清空。
    private static let rejectedEfforts = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    /// 发出请求并返回 AI 的回答。
    ///
    /// - Parameter reasoningEffort: 思考等级，对应接口里的 reasoning_effort 参数；nil 或空字符串表示不带这个参数。
    ///
    /// 思考等级哪几档能用取决于模型（有的模型不能设成"不思考"，有的根本不认这个参数），服务不接受时会返回 400。
    /// 遇到这种情况，这里去掉这个参数自动再试一次，并在结果里带一句说明，而不是直接让整次请求失败。
    ///
    /// - Parameter onPartial: 每收到一些就调用一次，参数是到目前为止的全部文字。中途断开时会抛出错误，已经交出去的文字不收回。
    static func complete(
        _ request: AIRequest, baseURL: String, model: String, apiKey: String, reasoningEffort: String? = nil,
        onPartial: (@MainActor @Sendable (String) -> Void)? = nil
    ) async throws -> AIResponse {
        let effort = reasoningEffort.flatMap { $0.isEmpty ? nil : $0 }
        let rejectionKey = "\(baseURL)|\(model)|\(effort ?? "")"
        guard let effort, !rejectedEfforts.withLock({ $0.contains(rejectionKey) }) else {
            return AIResponse(
                text: try await send(
                    request, baseURL: baseURL, model: model, apiKey: apiKey, reasoningEffort: nil,
                    onPartial: onPartial
                ),
                note: nil
            )
        }

        do {
            let text = try await send(
                request, baseURL: baseURL, model: model, apiKey: apiKey, reasoningEffort: effort,
                onPartial: onPartial
            )
            return AIResponse(text: text, note: nil)
        } catch AIError.http(let status, let body) where status == 400 {
            let text = try await send(
                request, baseURL: baseURL, model: model, apiKey: apiKey, reasoningEffort: nil,
                onPartial: onPartial
            )
            // 不带这个参数就成功了，说明问题确实出在思考等级上。
            rejectedEfforts.withLock { _ = $0.insert(rejectionKey) }
            let reason = body.count > 160 ? String(body.prefix(160)) + "…" : body
            return AIResponse(
                text: text,
                note: String(localized: "这个模型不接受现在选的思考等级，这次没有带这个设置。可以到“AI 助手”页换一档，或选“不指定”。服务的原话：\(reason)")
            )
        }
    }

    private static func send(
        _ request: AIRequest, baseURL: String, model: String, apiKey: String, reasoningEffort: String?,
        stream: Bool = true, onPartial: (@MainActor @Sendable (String) -> Void)?
    ) async throws -> String {
        let urlRequest = try makeURLRequest(
            request, baseURL: baseURL, model: model, apiKey: apiKey, reasoningEffort: reasoningEffort,
            stream: stream && onPartial != nil
        )
        guard stream, let onPartial else {
            let (data, response) = try await URLSession.shared.data(for: urlRequest)
            let (text, reason) = try answer(in: data, response: response)
            if let onPartial { try await checkComplete(text, reason: reason, onPartial: onPartial) }
            return text
        }

        let (bytes, response) = try await URLSession.shared.bytes(for: urlRequest)
        let http = response as? HTTPURLResponse
        let isEventStream = http?.value(forHTTPHeaderField: "Content-Type")?.contains("text/event-stream") == true
        guard isEventStream, (200..<300).contains(http?.statusCode ?? 0) else {
            // 出错了，或者服务不理会“边生成边发”、还是一次性返回：收完整份再看。
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            do {
                let (text, reason) = try answer(in: data, response: response)
                try await checkComplete(text, reason: reason, onPartial: onPartial)
                return text
            } catch AIError.http(let status, let body)
                where status == 400 && body.localizedCaseInsensitiveContains("stream") {
                // 服务明说不接受 stream 这个参数，按一次性返回的方式再试。
                return try await send(
                    request, baseURL: baseURL, model: model, apiKey: apiKey, reasoningEffort: reasoningEffort,
                    stream: false, onPartial: onPartial
                )
            }
        }

        var parser = AIStreamParser()
        var lastShown = ContinuousClock.now - .seconds(1)
        for try await line in bytes.lines {
            guard try parser.consume(line) else { continue }
            if parser.isFinished { break }
            // 字来得很快时，界面每秒最多更新二十次，省得白费力气。
            if ContinuousClock.now - lastShown >= .milliseconds(50), !parser.text.isEmpty {
                lastShown = .now
                await onPartial(parser.text)
            }
        }
        let text = parser.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 有的服务不发 [DONE]，有的不给结束原因。两样都没有，才是中途断了。
        guard parser.isFinished || parser.finishReason != nil else {
            await onPartial(text)
            throw AIError.interrupted
        }
        try await checkComplete(text, reason: parser.finishReason, onPartial: onPartial)
        return text
    }

    /// 服务说没写完就停了时，先把已有的文字交出去给用户看，再报错，不当成完整的回答。
    private static func checkComplete(
        _ text: String, reason: String?, onPartial: @MainActor @Sendable (String) -> Void
    ) async throws {
        guard let reason, ["length", "content_filter"].contains(reason) else { return }
        await onPartial(text)
        throw AIError.cutOff(reason)
    }

    /// 从一次性返回的内容里取出回答，和服务给的结束原因。
    private static func answer(in data: Data, response: URLResponse) throws -> (text: String, reason: String?) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw AIError.http(status: status, body: snippet(data))
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any]
        else {
            throw AIError.unexpectedResponse(snippet(data))
        }
        // 回答通常是一段字符串；个别服务会拆成几段，这里把其中的文字拼起来。
        let reason = choices.first?["finish_reason"] as? String
        if let content = message["content"] as? String {
            return (content.trimmingCharacters(in: .whitespacesAndNewlines), reason)
        }
        if let parts = message["content"] as? [[String: Any]] {
            let text = parts.compactMap { $0["text"] as? String }.joined()
            return (text.trimmingCharacters(in: .whitespacesAndNewlines), reason)
        }
        throw AIError.unexpectedResponse(snippet(data))
    }

    /// 拼出要发的网络请求。单独成一个函数，是为了不发请求也能核对它的结构。
    static func makeURLRequest(
        _ request: AIRequest, baseURL: String, model: String, apiKey: String, reasoningEffort: String? = nil,
        stream: Bool = false
    ) throws -> URLRequest {
        guard let url = endpoint(for: baseURL) else { throw AIError.badURL(baseURL) }

        // 只有文字时，内容就是一段字符串；带图片时，内容是"文字 + 图片"两段，图片转成文本编码内嵌在请求里。
        var prompt = request.prompt
        if let text = request.text, !text.isEmpty {
            prompt += "\n\n" + text
        }
        let content: Any
        if let imageData = request.imageData {
            let dataURL = "data:\(request.imageMIMEType);base64,\(imageData.base64EncodedString())"
            content = [
                ["type": "text", "text": prompt],
                ["type": "image_url", "image_url": ["url": dataURL]],
            ]
        } else {
            content = prompt
        }
        var body: [String: Any] = [
            "model": model.trimmingCharacters(in: .whitespaces),
            "messages": [["role": "user", "content": content]],
        ]
        if let reasoningEffort, !reasoningEffort.isEmpty {
            body["reasoning_effort"] = reasoningEffort
        }
        if stream { body["stream"] = true }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 90
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        return urlRequest
    }

    /// 用户填的地址可能带或不带末尾的斜杠，也可能已经写到了 /chat/completions，这里统一补齐。
    static func endpoint(for baseURL: String) -> URL? {
        var address = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while address.hasSuffix("/") {
            address.removeLast()
        }
        guard !address.isEmpty else { return nil }
        // 没写开头的 https:// 时替用户补上。
        if !address.contains("://") {
            address = "https://" + address
        }
        if !address.hasSuffix("/chat/completions") {
            address += "/chat/completions"
        }
        guard let url = URL(string: address), url.scheme != nil, url.host != nil else { return nil }
        return url
    }

    private static func snippet(_ data: Data) -> String {
        let text = String(data: data, encoding: .utf8) ?? String(localized: "（\(data.count) 字节，不是文字）")
        return text.count > 600 ? String(text.prefix(600)) + "…" : text
    }
}

/// 拼接边生成边发的回答。服务每次发来一行 `data: {…}`，里面是新增的几个字，最后一行是 `data: [DONE]`。
struct AIStreamParser {
    /// 到目前为止收到的全部文字，开头的空白已去掉。
    private(set) var text = ""
    private(set) var isFinished = false
    /// 服务给的结束原因：stop 是正常写完，length 是到了长度上限。还没给时为 nil。
    private(set) var finishReason: String?

    /// 处理一行。返回 true 表示有新内容，或者已经结束。
    mutating func consume(_ line: String) throws -> Bool {
        guard line.hasPrefix("data:") else { return false }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            isFinished = true
            return true
        }
        guard let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else {
            return false
        }
        // 生成到一半出错时，有的服务会在这里发来错误说明。
        if let error = object["error"], !(error is NSNull) {
            let message = (error as? [String: Any])?["message"] as? String
            throw AIError.unexpectedResponse(message ?? String(payload.prefix(600)))
        }
        let choices = object["choices"] as? [[String: Any]]
        if let reason = choices?.first?["finish_reason"] as? String, !reason.isEmpty {
            finishReason = reason
        }
        guard let delta = choices?.first?["delta"] as? [String: Any],
              let piece = delta["content"] as? String, !piece.isEmpty
        else { return false }
        text += piece
        if text.first?.isWhitespace == true { text = String(text.drop(while: \.isWhitespace)) }
        return true
    }
}
