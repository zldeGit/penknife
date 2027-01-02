import AppKit
import os

// swiftc -swift-version 6 Toolbox/Core/AI/{AIClient,AIAnswers}.swift Toolbox/Core/{Log,PasteboardContent,PasteboardGuard}.swift Tests/AIAnswersTests.swift -o build/AIAnswersTests && build/AIAnswersTests
// 用进程内的假服务回答，不联网；剪贴板用单独建的一块，不碰系统剪贴板。
@main
@MainActor
struct AIAnswersTests {
    static let service = AIService(baseURL: "https://fake.invalid/v1", model: "m", reasoningEffort: "")

    static func main() async throws {
        URLProtocol.registerClass(FakeService.self)
        try await checkCache()
        try await checkRegenerate()
        checkLastInput()
        checkPasteboard()
        checkSnapshot()
        checkImages()
        print("AIAnswersTests passed")
    }

    static func checkCache() async throws {
        let answers = AIAnswers()
        let id = UUID()
        func find(_ text: String, prompt: String = "译", service: AIService = service, command: UUID? = nil) -> AIAnswer? {
            answers.existing(command: command ?? id, prompt: prompt, service: service, input: .text(text))
        }
        func ask(_ text: String) -> AIAnswer {
            let input = AIInput.text(text)
            let answer = AIAnswer(request: input.request(prompt: "译"))
            answer.generate(service: service, apiKey: "k")
            answers.add(answer, command: id, prompt: "译", input: input)
            return answer
        }

        // 还没生成完就能找到同一份，生成完内容完整。没人显示它也会接着生成。
        let first = ask("1")
        precondition(first.isLoading && find("1") === first)
        try await finish(first)
        precondition(first.isComplete && first.text == "答1" && find("1") === first)

        // 内容、要求、模型、指令有一样不同，就不是同一次。
        precondition(find("2") == nil && find("1", prompt: "改") == nil && find("1", command: UUID()) == nil)
        var others = [service, service, service]
        others[0].baseURL = "https://other.invalid/v1"
        others[1].model = "m2"
        others[2].reasoningEffort = "high"
        for other in others { precondition(find("1", service: other) == nil) }

        // 只留最近用过的 5 次：刚用过“1”，再加 5 条时先挤掉的是“2”。
        for text in ["2", "3", "4", "5"] { try await finish(ask(text)) }
        precondition(find("1") === first)
        try await finish(ask("6"))
        precondition(find("2") == nil && find("1") === first && find("3") != nil && find("6") != nil)

        // 出错的、断在半截的都不留，下次重新请求。
        let failed = ask("fail")
        try await finish(failed)
        precondition(failed.errorMessage != nil && find("fail") == nil)
        let broken = ask("half")
        try await finish(broken)
        precondition(broken.text == "半句" && !broken.isComplete && broken.note != nil && find("half") == nil)

        // 连接中途断开的也不留。
        let cut = ask("cut")
        try await finish(cut)
        precondition(cut.text == "答cut" && !cut.isComplete && cut.note != nil && find("cut") == nil)

        // 换了模型再重新生成：算新模型的回答，旧模型的不再有。
        first.generate(service: others[1], apiKey: "k2")
        try await finish(first)
        precondition(find("1", service: others[1]) === first && find("1") == nil)

        answers.forget(command: id)
        precondition(find("1", service: others[1]) == nil)
    }

    /// 生成到一半重新生成：旧的那次不能再改动内容。
    static func checkRegenerate() async throws {
        let answer = AIAnswer(request: AIRequest(prompt: "译", text: "slow"))
        answer.generate(service: service, apiKey: "k")
        try await Task.sleep(for: .milliseconds(60))
        answer.generate(service: service, apiKey: "k")
        try await finish(answer)
        precondition(answer.isComplete && answer.text == "答slow")
        try await Task.sleep(for: .milliseconds(300))
        precondition(answer.text == "答slow" && answer.errorMessage == nil && !answer.isLoading)
        precondition(!AIAnswer(text: "现成的").canRegenerate)
    }

    static func checkLastInput() {
        let answers = AIAnswers()
        let translate = UUID(), polish = UUID()
        func last(_ id: UUID, _ count: Int) -> String? { answers.lastInput(command: id, changeCount: count)?.identity }
        precondition(last(translate, 10) == nil)
        answers.remember(.text("甲"), command: translate, changeCount: 10)
        answers.remember(.text("乙"), command: polish, changeCount: 10)
        // 没复制过新东西，打开上次的；复制过就不是。
        precondition(last(translate, 10) == "text:甲" && last(translate, 11) == nil)
        // 复制译文：对翻译不算新内容，对润色算。
        answers.ignoreOwnAnswer(command: translate, changeCount: 11)
        precondition(last(translate, 11) == "text:甲" && last(polish, 11) == nil)
        // 已经有新内容时，后面的变化不能把它盖掉。
        answers.ignoreClipboardChange(from: 11, to: 12)
        precondition(last(translate, 12) == "text:甲" && last(polish, 12) == nil)
        // 先复制了别的（13），再复制译文（14）：剪贴板里是译文，仍然不算新内容。
        answers.ignoreOwnAnswer(command: translate, changeCount: 14)
        precondition(last(translate, 14) == "text:甲")
    }

    static func checkPasteboard() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        func read(_ contents: [NSPasteboard.PasteboardType: Data]) -> String {
            pasteboard.declareTypes(Array(contents.keys), owner: nil)
            for (type, data) in contents { pasteboard.setData(data, forType: type) }
            switch PasteboardContent.read(pasteboard) {
            case .text(let text): return text
            case .image: return "图"
            case nil: return "无"
            }
        }
        let png = picture(width: 4, height: 4)
        let tiff = NSBitmapImageRep(data: png)!.tiffRepresentation!
        precondition(read([.string: Data("字".utf8)]) == "字")
        precondition(read([.string: Data(" \n".utf8)]) == "无")
        precondition(read([.png: png]) == "图" && read([.tiff: tiff]) == "图")
        // 表格附带的图不要，浏览器附带的网址不要。
        precondition(read([.png: png, .string: Data("单元格".utf8)]) == "单元格")
        precondition(read([.png: png, .string: Data("https://a.com/x.png".utf8)]) == "图")
        precondition(read([.fileURL: Data("file:///a.png".utf8), .string: Data("a.png".utf8)]) == "无")

        // 替用户按 ⌘C 之后：真选中的才算，编辑器自己复制的整行、访达里的文件都不算。
        func selected(_ contents: [NSPasteboard.PasteboardType: Data]) -> String? {
            _ = read(contents)
            return PasteboardContent.selectedText(copiedTo: pasteboard)
        }
        let text = Data("一行".utf8)
        let chromium = NSPasteboard.PasteboardType("org.chromium.web-custom-data")
        let zed = NSPasteboard.PasteboardType("zed-metadata")
        func vscode(_ empty: Bool) -> Data {
            // 前面多一个字节，确认不要求对齐。
            Data([0]) + "vscode-editor-data{\"version\":1,\"isFromEmptySelection\":\(empty)}".data(using: .utf16LittleEndian)!
        }
        precondition(selected([.string: text]) == "一行" && selected([.png: png]) == nil)
        precondition(selected([.string: text, chromium: vscode(true)]) == nil)
        precondition(selected([.string: text, chromium: vscode(false)]) == "一行")
        precondition(selected([.string: text, zed: Data(#"[{"len":3,"is_entire_line":true}]"#.utf8)]) == nil)
        precondition(selected([.string: text, zed: Data(#"[{"is_entire_line":false},{"is_entire_line":true}]"#.utf8)]) == "一行")
        precondition(selected([.fileURL: Data("file:///a.png".utf8), .string: Data("a.png".utf8)]) == nil)
    }

    /// 借用剪贴板之后要能恢复原样，“别记录我”的标记也不能丢。
    static func checkSnapshot() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        func roundTrip() {
            let saved = PasteboardSnapshot(pasteboard)
            pasteboard.clearContents()
            pasteboard.setString("临时", forType: .string)
            precondition(!PasteboardGuard.isPrivate(pasteboard))
            saved.restore(to: pasteboard)
        }
        let png = picture(width: 4, height: 4)
        pasteboard.declareTypes([.string, .png], owner: nil)
        pasteboard.setString("原文", forType: .string)
        pasteboard.setData(png, forType: .png)
        roundTrip()
        precondition(pasteboard.string(forType: .string) == "原文" && pasteboard.data(forType: .png) == png)
        precondition(!PasteboardGuard.isPrivate(pasteboard))

        // 标记只有名字、没有内容。
        pasteboard.declareTypes([.string, PasteboardGuard.concealedType], owner: nil)
        pasteboard.setString("密码", forType: .string)
        precondition(PasteboardGuard.isPrivate(pasteboard))
        roundTrip()
        precondition(pasteboard.string(forType: .string) == "密码" && PasteboardGuard.isPrivate(pasteboard))

        pasteboard.clearContents()
        roundTrip()
        precondition(pasteboard.types?.isEmpty != false)
    }

    static func checkImages() {
        let big = picture(width: 3200, height: 800)
        let jpeg = NSBitmapImageRep(data: ImageForAI.jpeg(from: big)!)!
        precondition(jpeg.pixelsWide == 1600 && jpeg.pixelsHigh == 400)
        let small = NSBitmapImageRep(data: ImageForAI.jpeg(from: picture(width: 40, height: 20))!)!
        precondition(small.pixelsWide == 40 && small.pixelsHigh == 20)
        // 透明的地方变成白色，不是黑色。
        precondition(small.colorAt(x: 5, y: 5)!.brightnessComponent > 0.95)
        precondition(ImageForAI.jpeg(from: Data("不是图".utf8)) == nil)

        // 指纹按原图算。同一张图处理过，就能找回压缩好的那份。
        let print = ImageForAI.fingerprint(big)
        precondition(print == ImageForAI.fingerprint(big) && print != ImageForAI.fingerprint(picture(width: 3200, height: 801)))
        let answers = AIAnswers()
        let input = AIInput.image(fingerprint: print, jpeg: Data([1]))
        answers.add(AIAnswer(text: "译文"), command: UUID(), prompt: "译", input: input)
        guard case .image(_, let found) = answers.image(fingerprint: print) else { preconditionFailure() }
        precondition(found == Data([1]) && answers.image(fingerprint: "别的") == nil)
    }

    /// 一张全透明的 PNG。
    static func picture(width: Int, height: Int) -> Data {
        NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!.representation(using: .png, properties: [:])!
    }

    static func finish(_ answer: AIAnswer) async throws {
        for _ in 0..<300 where answer.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        precondition(!answer.isLoading, "等了 3 秒还没结束")
    }
}

/// 按收到的文字决定怎么回答：fail 报错，half 说一半就报错，cut 不说结束就断开，其他的回“答 + 原文”。
final class FakeService: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fake.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let message = (json?["messages"] as? [[String: Any]])?.first?["content"] as? String ?? ""
        let text = message.components(separatedBy: "\n\n").last ?? ""
        let response = HTTPURLResponse(
            url: request.url!, statusCode: text == "fail" ? 500 : 200, httpVersion: nil,
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        func send(_ line: String) { client?.urlProtocol(self, didLoad: Data("data: \(line)\n\n".utf8)) }
        func piece(_ text: String) { send("{\"choices\":[{\"delta\":{\"content\":\"\(text)\"}}]}") }
        switch text {
        case "fail": send("坏了")
        case "half":
            piece("半句")
            Thread.sleep(forTimeInterval: 0.05)
            send("{\"error\":{\"message\":\"overloaded\"}}")
        default:
            piece("答")
            Thread.sleep(forTimeInterval: text == "slow" ? 0.15 : 0.02)
            piece(text)
            if text != "cut" { send("[DONE]") }
        }
        client?.urlProtocolDidFinishLoading(self)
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
