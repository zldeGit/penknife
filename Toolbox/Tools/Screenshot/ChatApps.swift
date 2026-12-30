import Foundation

/// 能接收截图的 AI 软件或终端，以及往它的输入框里贴图要按哪个键。
struct ChatApp: Equatable, Identifiable, Sendable {
    enum PasteKey: Sendable {
        case commandV
        /// 终端里的 Claude Code 和 Codex 用 ⌃V 贴图，⌘V 在多数终端里只能贴文字。
        case controlV

        var symbol: String {
            switch self {
            case .commandV: "⌘V"
            case .controlV: "⌃V"
            }
        }
    }

    /// 应用的唯一标识。
    let id: String
    let pasteKey: PasteKey

    /// 支持的软件。没有用过的，按这里的顺序排。
    static let known: [ChatApp] = [
        ChatApp(id: "com.anthropic.claudefordesktop", pasteKey: .commandV),
        // Codex 和新版 ChatGPT 是同一个标识。
        ChatApp(id: "com.openai.codex", pasteKey: .commandV),
        // 旧版 ChatGPT。
        ChatApp(id: "com.openai.chat", pasteKey: .commandV),
        ChatApp(id: "com.stablyai.orca", pasteKey: .commandV),
        ChatApp(id: "com.apple.Terminal", pasteKey: .controlV),
        ChatApp(id: "com.googlecode.iterm2", pasteKey: .controlV),
        ChatApp(id: "com.mitchellh.ghostty", pasteKey: .controlV),
        ChatApp(id: "dev.warp.Warp-Stable", pasteKey: .controlV),
    ]
}

/// 记住这些软件用过的先后，用来决定截图发给谁。
struct RecentChatApps {
    /// 最近用过的在最前面。
    private var ids: [String] = []

    /// 某个应用切到了最前面。不在支持清单里的不记。
    mutating func used(_ id: String?) {
        guard let id, ChatApp.known.contains(where: { $0.id == id }) else { return }
        ids.removeAll { $0 == id }
        ids.insert(id, at: 0)
    }

    /// 现在能发的有哪些：开着的、没被用户关掉的。最近用过的在前，没记到用过的排在后面。
    func candidates(running: Set<String>, turnedOff: Set<String>) -> [ChatApp] {
        let usable = ChatApp.known.filter { running.contains($0.id) && !turnedOff.contains($0.id) }
        let recent = ids.compactMap { id in usable.first { $0.id == id } }
        return recent + usable.filter { !ids.contains($0.id) }
    }
}
