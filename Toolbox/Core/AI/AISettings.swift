import Foundation
import Observation

/// 一条 AI 指令：一句交给 AI 的话，加一个名字，可以配多个快捷键和手势。
/// 用的时候，把这句话和要处理的内容（选中的文字、剪贴板内容或一张截图）一起发给 AI。
struct AICommand: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    /// 交给 AI 的要求。要处理的内容会附在它后面。
    var prompt: String
    var combo: ShortcutBindings?

    /// 预置的"翻译"指令的固定编号。其他地方要直接调用翻译时靠它找到这一条。
    static let translateID = UUID(uuidString: "00000000-0000-0000-0000-00000000A001")!

    // 其余三条预置指令也用固定编号。这样用户给它们改了名之后，"恢复预置指令"仍然认得出哪些已经在清单里。
    static let polishID = UUID(uuidString: "00000000-0000-0000-0000-00000000A002")!
    static let explainID = UUID(uuidString: "00000000-0000-0000-0000-00000000A003")!
    static let summarizeID = UUID(uuidString: "00000000-0000-0000-0000-00000000A004")!

    static let presets: [AICommand] = [
        AICommand(
            id: translateID,
            name: String(localized: "翻译"),
            prompt: String(localized: "把下面的内容翻译一下：如果它是中文，就译成英文；如果是其他语言，就译成中文。只输出译文，不要解释，不要加引号。")
        ),
        AICommand(id: polishID, name: String(localized: "润色"), prompt: String(localized: "在不改变原意和语言的前提下，把下面的文字改得更通顺、更简洁。只输出改好的文字。")),
        AICommand(id: explainID, name: String(localized: "解释"), prompt: String(localized: "用简单直白的中文解释下面的内容。如果是报错信息，说明原因和通常的解决办法。")),
        AICommand(id: summarizeID, name: String(localized: "总结"), prompt: String(localized: "用中文总结下面内容的要点，分条列出，尽量简短。")),
    ]
}

/// AI 的全部设置：接口地址、模型、密钥，以及指令清单。各个工具共用这一份。
///
/// 接口按 OpenAI 的格式调用。很多服务商和本机运行的模型都兼容这个格式，所以只要填地址、模型名、密钥三样。
@MainActor
@Observable
final class AISettings {
    static let shared = AISettings()

    /// 接口地址，例如服务商给的以 /v1 结尾的那个地址。
    var baseURL = ""
    /// 模型名，照服务商给的填。
    var model = ""
    var commands: [AICommand] = AICommand.presets
    /// 思考等级：让 AI 回答前"想"多久。想得越久通常答得越细，但更慢、更贵。
    /// 存的是发给接口的原值；空字符串表示不指定，由服务按它自己的默认方式处理。默认是"不思考"，求快。
    var reasoningEffort = "none"

    /// 可以选的思考等级。value 是 OpenAI 接口格式里 reasoning_effort 这个参数的取值。
    /// 具体哪几档能用取决于模型：有的模型不能设成不思考，有的模型根本不认这个参数。
    static let reasoningOptions: [(value: String, title: String)] = [
        ("none", String(localized: "不思考")),
        ("minimal", String(localized: "极少")),
        ("low", String(localized: "低")),
        ("medium", String(localized: "中")),
        ("high", String(localized: "高")),
        ("xhigh", String(localized: "最高")),
        ("", String(localized: "不指定（由服务自己决定）")),
    ]

    /// 钥匙串里有没有存密钥。密钥本身不放在这里，用的时候才去钥匙串取。
    private(set) var hasAPIKey = false

    @ObservationIgnored private let fileURL: URL
    private static let keychainAccount = "ai-api-key"

    private struct Stored: Codable {
        var baseURL: String
        var model: String
        var commands: [AICommand]
        /// 后来才加的设置，旧的设置文件里没有它，所以允许为空。
        var reasoningEffort: String?
    }

    private init() {
        fileURL = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Toolbox", isDirectory: true)
            .appendingPathComponent("ai.json")
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            baseURL = stored.baseURL
            model = stored.model
            commands = stored.commands
            reasoningEffort = stored.reasoningEffort ?? "none"
        }
        hasAPIKey = Keychain.read(Self.keychainAccount) != nil
    }

    /// 地址、模型、密钥三样是否都填了。
    var isConfigured: Bool {
        !baseURL.trimmingCharacters(in: .whitespaces).isEmpty
            && !model.trimmingCharacters(in: .whitespaces).isEmpty
            && hasAPIKey
    }

    var service: AIService {
        AIService(baseURL: baseURL, model: model, reasoningEffort: reasoningEffort)
    }

    var translateCommand: AICommand? {
        commands.first { $0.id == AICommand.translateID }
    }

    /// 改了地址、模型或指令清单之后调用，存到设置文件。密钥不在这个文件里。
    func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(Stored(
                baseURL: baseURL, model: model, commands: commands, reasoningEffort: reasoningEffort
            ))
                .write(to: fileURL, options: .atomic)
        } catch {
            Log.info("保存 AI 设置失败：\(error.localizedDescription)")
        }
    }

    /// 把密钥存进钥匙串；传空字符串表示删除。返回是否成功。
    @discardableResult
    func setAPIKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let succeeded = Keychain.write(trimmed, account: Self.keychainAccount)
        // 密钥多半是复制过来的，让剪贴板历史把记下的那一条删掉，密钥只留在钥匙串里。
        PasteboardGuard.forget(trimmed)
        // 以钥匙串里实际有没有为准，不假设写入一定成功。
        hasAPIKey = Keychain.read(Self.keychainAccount) != nil
        return succeeded
    }

    /// 从钥匙串取出密钥。只在真正发请求时调用，不要打进日志。
    func apiKey() -> String? {
        Keychain.read(Self.keychainAccount)
    }
}
