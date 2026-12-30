import AppKit
import Carbon.HIToolbox
import Observation

/// 把截图带进 AI 对话：切到用户最近用过的那个 AI 软件，替用户按一下粘贴。
/// 只贴进输入框，不按发送。
@MainActor
@Observable
final class ChatSender {
    /// 一个正开着、可以发过去的软件。
    struct Target: Identifiable, Sendable {
        let app: ChatApp
        let name: String
        let pid: pid_t
        let url: URL
        var id: String { app.id }
    }

    /// 设置页里列出的一行：本机装了的软件。
    struct Installed: Identifiable {
        let id: String
        let name: String
    }

    private(set) var installed: [Installed] = []
    /// 用户在设置页里关掉的软件，不往那里发。
    var turnedOff: Set<String> = []

    @ObservationIgnored private var recent = RecentChatApps()
    @ObservationIgnored private var pasting: Task<Void, Never>?

    init() {
        // Penknife 启动之前用过谁，系统不会告诉我们。用窗口的前后顺序代替：越靠前的越是刚用过的。
        for pid in OnScreenWindows.ownersFrontToBack().reversed() {
            recent.used(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
        }
        // 应用一直开着，这个对象也一直在，不需要撤掉通知。
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let id = app?.bundleIdentifier
            MainActor.assumeIsolated { self?.recent.used(id) }
        }
    }

    /// 现在能发给谁，第一个是最近用过的。
    func targets() -> [Target] {
        var running: [String: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications {
            if let id = app.bundleIdentifier, running[id] == nil { running[id] = app }
        }
        return recent.candidates(running: Set(running.keys), turnedOff: turnedOff).compactMap { known in
            guard let app = running[known.id], let url = app.bundleURL else { return nil }
            return Target(app: known, name: app.localizedName ?? known.id, pid: app.processIdentifier, url: url)
        }
    }

    /// 重新看一遍本机装了哪些。打开设置页时调用。
    func refreshInstalled() {
        installed = ChatApp.known.compactMap { app in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id).map {
                Installed(id: app.id, name: AppEntry(appURL: $0).name)
            }
        }
    }

    /// 图已经放进剪贴板之后调用：切到那个软件，等它到了最前面再替用户按粘贴。
    ///
    /// 图一直留在剪贴板里，不恢复成原来的内容：终端里的 AI 收到按键后要过一会儿才来读剪贴板，
    /// 恢复早了会读到别的东西；万一没贴进去，用户也能自己再按一次。
    func paste(into target: Target) {
        pasting?.cancel()
        let name = target.name
        let key = target.app.pasteKey.symbol

        if NSWorkspace.shared.frontmostApplication?.processIdentifier != target.pid {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            // 系统在后台线程调用这个回调，所以标成可跨线程。
            NSWorkspace.shared.openApplication(at: target.url, configuration: configuration) { @Sendable _, error in
                if let error { Log.info("切到 \(name) 失败：\(error.localizedDescription)") }
            }
        }

        pasting = Task {
            let arrived = await Self.waitUntilFront(target.pid)
            guard !Task.isCancelled else { return }
            guard arrived else {
                Toast.show("没能切到 \(name)。图已经复制好，可以自己切过去粘贴。", seconds: 4)
                return
            }
            guard KeySender.isTrusted else {
                Toast.show("图已经复制好，按 \(key) 贴进 \(name)。\n打开“辅助功能”授权后可以自动贴。", seconds: 4)
                return
            }
            // 软件到了最前面，还要一小会儿才把光标放回输入框。
            try? await Task.sleep(for: .milliseconds(200))
            // 等的这段时间里用户可能又切走了，这时不能把图贴到别处去。
            guard !Task.isCancelled,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else { return }
            await KeySender.press(KeyCombo(
                keyCode: UInt32(kVK_ANSI_V),
                modifiers: UInt32(target.app.pasteKey == .commandV ? cmdKey : controlKey)
            ))
            // 图有没有真的进输入框，从外面看不出来，所以顺带告诉用户没进去怎么办。
            Toast.show("已贴到 \(name)。没看到图的话，点一下输入框再按 \(key)。", seconds: 3)
        }
    }

    /// 等某个程序到最前面，最多 1.5 秒。
    private static func waitUntilFront(_ pid: pid_t) async -> Bool {
        for _ in 0..<75 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { return true }
            try? await Task.sleep(for: .milliseconds(20))
            if Task.isCancelled { return false }
        }
        return false
    }
}
