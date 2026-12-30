import Foundation

// swiftc -swift-version 6 Toolbox/Tools/Screenshot/ChatApps.swift Tests/ChatAppsTests.swift -o build/ChatAppsTests && build/ChatAppsTests
// 只测截图该发给哪个软件，不切换应用，也不发送按键。
@main
struct ChatAppsTests {
    static func main() {
        let claude = "com.anthropic.claudefordesktop", codex = "com.openai.codex"
        let orca = "com.stablyai.orca", terminal = "com.apple.Terminal", browser = "com.apple.Safari"
        let all: Set<String> = [claude, codex, orca, terminal, browser]
        precondition(Set(ChatApp.known.map(\.id)).count == ChatApp.known.count)

        // 一个都没用过：按清单的顺序，浏览器不算。
        var recent = RecentChatApps()
        func ids(running: Set<String> = all, off: Set<String> = []) -> [String] {
            recent.candidates(running: running, turnedOff: off).map(\.id)
        }
        precondition(ids() == [claude, codex, orca, terminal])

        // 用过 Orca，再去浏览器截图：还是发给 Orca。
        recent.used(orca)
        recent.used(browser)
        recent.used(nil)
        precondition(ids() == [orca, claude, codex, terminal])

        // 最近用过的在最前，来回切换不会重复出现。
        recent.used(terminal)
        recent.used(orca)
        recent.used(terminal)
        precondition(ids() == [terminal, orca, claude, codex])

        // 关掉的、已经退出的不发，轮到下一个。
        precondition(ids(off: [terminal]) == [orca, claude, codex])
        precondition(ids(running: [claude, browser]) == [claude])
        precondition(ids(running: [browser]).isEmpty)
        precondition(ids(running: [terminal], off: [terminal]).isEmpty)

        // 桌面软件用 ⌘V，终端用 ⌃V。
        let keys = Dictionary(uniqueKeysWithValues: ChatApp.known.map { ($0.id, $0.pasteKey.symbol) })
        precondition(keys[claude] == "⌘V" && keys[orca] == "⌘V" && keys[terminal] == "⌃V")
        print("ChatAppsTests passed")
    }
}
