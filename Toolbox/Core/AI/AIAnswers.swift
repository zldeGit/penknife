import Foundation
import Observation

/// 交给 AI 处理的内容：一段文字，或一张图。
enum AIInput: Sendable {
    case text(String)
    /// fingerprint 是原图的指纹，压缩之前算的；jpeg 是压缩后要发出去的内容。
    case image(fingerprint: String, jpeg: Data)

    /// 用来判断“是不是同一份内容”。图片只比原图的指纹，和怎么压缩无关。
    var identity: String {
        switch self {
        case .text(let text): "text:" + text
        case .image(let fingerprint, _): "image:" + fingerprint
        }
    }

    func request(prompt: String) -> AIRequest {
        switch self {
        case .text(let text): AIRequest(prompt: prompt, text: text)
        case .image(_, let jpeg): AIRequest(prompt: prompt, imageData: jpeg, imageMIMEType: "image/jpeg")
        }
    }
}

/// 用哪个接口、哪个模型、哪档思考等级。
struct AIService: Hashable, Sendable {
    var baseURL: String
    var model: String
    var reasoningEffort: String
}

/// AI 的一次回答。结果小窗口显示的就是它。
/// 它不归小窗口所有：小窗口关掉后可以接着生成，再打开时看到的是同一份。
@MainActor
@Observable
final class AIAnswer {
    private(set) var text = ""
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    /// 回答之外要顺带告诉用户的一句话（例如“这个模型不接受思考等级设置”）。
    private(set) var note: String?
    /// 完整地生成完了。中断的、出错的都不算。
    private(set) var isComplete = false

    @ObservationIgnored private let request: AIRequest?
    /// 这份回答是用哪个接口和模型生成的。
    @ObservationIgnored private(set) var service: AIService?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// 第几次生成。重新生成后，上一次迟到的内容靠它认出来并丢掉。
    @ObservationIgnored private var round = 0

    init(request: AIRequest) {
        self.request = request
    }

    /// 不经过 AI 的一段现成文字，例如从图里提取出来的字。
    init(text: String) {
        self.text = text
        isComplete = true
        request = nil
    }

    init(errorMessage: String) {
        self.errorMessage = errorMessage
        request = nil
    }

    var canRegenerate: Bool { request != nil && !isLoading }

    /// 开始生成。已经有回答时会清掉，从头再来一次。
    /// 接口和密钥每次一起传进来：只换密钥、不换接口的话，会把新密钥发给旧的服务。
    func generate(service: AIService, apiKey: String) {
        guard let request else { return }
        self.service = service
        task?.cancel()
        round += 1
        let round = round
        text = ""
        errorMessage = nil
        note = nil
        isComplete = false
        isLoading = true
        let start = ContinuousClock.now
        task = Task {
            do {
                let response = try await AIClient.complete(
                    request, baseURL: service.baseURL, model: service.model, apiKey: apiKey,
                    reasoningEffort: service.reasoningEffort,
                    onPartial: {
                        guard self.round == round else { return }
                        if self.text.isEmpty { Log.info("AI 开始回答，等了 \(ContinuousClock.now - start)") }
                        self.text = $0
                    }
                )
                guard self.round == round else { return }
                text = response.text
                note = response.note
                isComplete = !text.isEmpty
                Log.info("AI 回答完成，用了 \(ContinuousClock.now - start)")
            } catch {
                guard self.round == round else { return }
                if text.isEmpty {
                    errorMessage = error.localizedDescription
                } else {
                    // 已经显示了一部分：留着给用户看，但不算完整的回答。
                    note = String(localized: "回答没有生成完就断了：\(error.localizedDescription)")
                }
            }
            isLoading = false
        }
    }

    func cancel() {
        round += 1
        task?.cancel()
        isLoading = false
    }
}

/// 记住每条指令最近几次的回答，同样的内容不用再问一遍。只放在内存里，退出 Penknife 就没了。
@MainActor
final class AIAnswers {
    static let shared = AIAnswers()
    /// 每条指令各记这么多次。
    static let limit = 5

    private struct Entry {
        let prompt: String
        let input: AIInput
        let answer: AIAnswer
    }

    /// 某条指令上一次处理的内容，和当时剪贴板的“变化次数”。
    private struct Last {
        let input: AIInput
        var changeCount: Int
    }

    /// 按指令分开记，最近用过的排最前面。
    private var entries: [UUID: [Entry]] = [:]
    private var last: [UUID: Last] = [:]

    /// 找一份现成的回答：内容、要求、接口、模型、思考等级全都一样才算。正在生成的也算，出错和中断的不算。
    func existing(command: UUID, prompt: String, service: AIService, input: AIInput) -> AIAnswer? {
        entries[command]?.removeAll { !$0.answer.isLoading && !$0.answer.isComplete }
        guard let index = entries[command]?.firstIndex(where: {
            $0.prompt == prompt && $0.answer.service == service && $0.input.identity == input.identity
        }), let entry = entries[command]?.remove(at: index) else { return nil }
        entries[command]?.insert(entry, at: 0)
        return entry.answer
    }

    /// 记下一份新的回答。超出数量时，最久没用过的那份不再记着。
    func add(_ answer: AIAnswer, command: UUID, prompt: String, input: AIInput) {
        let entry = Entry(prompt: prompt, input: input, answer: answer)
        entries[command] = Array(([entry] + (entries[command] ?? [])).prefix(Self.limit))
    }

    /// 这张图最近处理过的话，直接拿来用，不用再压缩一遍。
    func image(fingerprint: String) -> AIInput? {
        let identity = AIInput.image(fingerprint: fingerprint, jpeg: Data()).identity
        return entries.values.joined().first { $0.input.identity == identity }?.input
    }

    // MARK: - 上一次处理的内容

    func remember(_ input: AIInput, command: UUID, changeCount: Int) {
        last[command] = Last(input: input, changeCount: changeCount)
    }

    /// 从上次处理到现在没有复制过新东西时，返回上次处理的内容；复制过就返回 nil。
    func lastInput(command: UUID, changeCount: Int) -> AIInput? {
        guard let last = last[command], last.changeCount == changeCount else { return nil }
        return last.input
    }

    /// Penknife 临时借用了一下剪贴板，用完已经恢复原样，不算用户复制了新东西。
    /// 借用之前就有新内容的指令不受影响，那份新内容还在。
    func ignoreClipboardChange(from old: Int, to new: Int) {
        for id in last.keys where last[id]?.changeCount == old {
            last[id]?.changeCount = new
        }
    }

    /// 剪贴板里现在放的是这条指令自己的回答，对它来说不是新内容。
    /// 之前复制过别的也一样：那份内容已经被回答盖掉了。
    func ignoreOwnAnswer(command: UUID, changeCount: Int) {
        last[command]?.changeCount = changeCount
    }

    /// 指令被删掉了，它的回答也不用留。
    func forget(command: UUID) {
        entries[command] = nil
        last[command] = nil
    }
}
