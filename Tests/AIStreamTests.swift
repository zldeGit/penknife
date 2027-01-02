import Foundation
import os

// swiftc -swift-version 6 Toolbox/Core/AI/AIClient.swift Tests/AIStreamTests.swift -o build/AIStreamTests && build/AIStreamTests
// 用进程内的假服务回答，不联网。
@main
struct AIStreamTests {
    static func main() async throws {
        try checkParser()
        URLProtocol.registerClass(FakeService.self)

        // 边生成边发：陆续收到越来越长的文字，最后是完整回答。
        var (answer, parts, bodies) = try await ask([.stream(["你", "好，", "世界"], end: "data: [DONE]\n\n")])
        precondition(answer.text == "你好，世界" && answer.note == nil)
        precondition(parts.first == "你" && parts.allSatisfy { "你好，世界".hasPrefix($0) })
        precondition(bodies.count == 1 && bodies[0]["stream"] as? Bool == true)

        // 没有 [DONE]、但给了结束原因的也算完整；反过来也一样（上面那次）。
        func end(_ reason: String) -> String { "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"\(reason)\"}]}\n\n" }
        (answer, _, _) = try await ask([.stream(["完整"], end: end("stop"))])
        precondition(answer.text == "完整")

        // 两样都没有，是中途断了；到了长度上限，是被截断了。都要报错，并且先把已有的文字全部交出来。
        try await checkUnfinished([.stream(["半", "句"], end: "")], "半句") {
            if case .interrupted = $0 { true } else { false }
        }
        try await checkUnfinished([.stream(["半", "句"], end: end("length") + "data: [DONE]\n\n")], "半句") {
            if case .cutOff("length") = $0 { true } else { false }
        }
        try await checkUnfinished(
            [.json(200, #"{"choices":[{"finish_reason":"length","message":{"content":"一半"}}]}"#)], "一半"
        ) { if case .cutOff("length") = $0 { true } else { false } }

        // 服务不理会 stream，一次性返回。
        (answer, parts, bodies) = try await ask([.json(200, #"{"choices":[{"message":{"content":" 一次给完 "}}]}"#)])
        precondition(answer.text == "一次给完" && parts.isEmpty && bodies.count == 1)

        // 服务明说不接受 stream：去掉它再试一次，思考等级保留。
        (answer, _, bodies) = try await ask([
            .json(400, #"{"error":{"message":"stream is not supported"}}"#),
            .json(200, #"{"choices":[{"message":{"content":"退回成功"}}]}"#),
        ], effort: "low")
        precondition(answer.text == "退回成功" && answer.note == nil)
        precondition(bodies[1]["stream"] == nil && bodies[1]["reasoning_effort"] as? String == "low")

        // 不接受思考等级：去掉它再试，仍然边生成边发，并带一句说明。
        (answer, _, bodies) = try await ask([
            .json(400, #"{"error":{"message":"bad reasoning_effort"}}"#),
            .stream(["好"], end: "data: [DONE]\n\n"),
        ], effort: "xhigh")
        precondition(answer.text == "好" && answer.note != nil)
        precondition(bodies[1]["stream"] as? Bool == true && bodies[1]["reasoning_effort"] == nil)

        // 生成到一半服务报错：抛出错误，不能当成完整回答。
        do {
            _ = try await ask([.stream(["半句"], end: "data: {\"error\":{\"message\":\"overloaded\"}}\n\n")])
            preconditionFailure("应该报错")
        } catch AIError.unexpectedResponse(let message) {
            precondition(message == "overloaded")
        }

        // “测试连接”不需要边生成边发，请求里不带 stream。
        let plain = try AIClient.makeURLRequest(AIRequest(prompt: "a"), baseURL: "a.com/v1", model: "m", apiKey: "k")
        precondition(!String(decoding: plain.httpBody!, as: UTF8.self).contains("stream"))
        print("AIStreamTests passed")
    }

    @MainActor static func checkUnfinished(
        _ replies: [FakeService.Reply], _ expected: String, _ matches: (AIError) -> Bool
    ) async throws {
        FakeService.state.withLock { $0 = .init(replies: replies) }
        var shown = ""
        do {
            _ = try await AIClient.complete(
                AIRequest(prompt: "问"), baseURL: "https://fake.invalid/v1", model: "m", apiKey: "k",
                onPartial: { shown = $0 }
            )
            preconditionFailure("应该报错")
        } catch let error as AIError {
            precondition(matches(error) && shown == expected, "\(error) \(shown)")
        }
    }

    static func checkParser() throws {
        var parser = AIStreamParser()
        func check(_ line: String, _ expected: Bool) throws {
            let changed = try parser.consume(line)
            precondition(changed == expected, line)
        }
        try check("", false)
        try check(": ping", false)
        try check("event: message", false)
        // 第一段常常只有角色没有文字；开头的换行去掉，中间的保留。
        try check(#"data: {"choices":[{"delta":{"role":"assistant","content":""}}]}"#, false)
        try check(#"data: {"choices":[{"delta":{"content":"\n\n第一行"}}]}"#, true)
        try check(#"data:{"choices":[{"delta":{"content":"\n第二行"}}]}"#, true)
        try check(#"data: {"choices":[],"usage":{"total_tokens":3}}"#, false)
        try check(#"data: {"choices":[{"delta":{"reasoning_content":"想一想"}}]}"#, false)
        precondition(parser.text == "第一行\n第二行" && !parser.isFinished)
        try check("data: [DONE]", true)
        precondition(parser.isFinished)
    }

    @MainActor static func ask(
        _ replies: [FakeService.Reply], effort: String? = nil
    ) async throws -> (AIResponse, [String], [[String: Any]]) {
        FakeService.state.withLock { $0 = .init(replies: replies) }
        var parts: [String] = []
        let answer = try await AIClient.complete(
            AIRequest(prompt: "问"), baseURL: "https://fake.invalid/v1", model: "m-\(UUID())", apiKey: "k",
            reasoningEffort: effort, onPartial: { parts.append($0) }
        )
        let bodies = FakeService.state.withLock { $0.bodies }
            .map { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] ?? [:] }
        return (answer, parts, bodies)
    }
}

final class FakeService: URLProtocol, @unchecked Sendable {
    enum Reply: Sendable {
        case json(Int, String)
        case stream([String], end: String)
    }
    struct State: Sendable {
        var replies: [Reply] = []
        var bodies: [Data] = []
    }
    static let state = OSAllocatedUnfairLock(initialState: State())

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fake.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        let reply = Self.state.withLock { state in
            state.bodies.append(body)
            return state.replies.removeFirst()
        }
        switch reply {
        case .json(let status, let text):
            respond(status, "application/json")
            client?.urlProtocol(self, didLoad: Data(text.utf8))
        case .stream(let pieces, let end):
            respond(200, "text/event-stream; charset=utf-8")
            for piece in pieces {
                client?.urlProtocol(self, didLoad: Data("data: {\"choices\":[{\"delta\":{\"content\":\"\(piece)\"}}]}\n\n".utf8))
                Thread.sleep(forTimeInterval: 0.08)
            }
            client?.urlProtocol(self, didLoad: Data(end.utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    private func respond(_ status: Int, _ type: String) {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return data }
            data.append(buffer, count: count)
        }
    }
}
