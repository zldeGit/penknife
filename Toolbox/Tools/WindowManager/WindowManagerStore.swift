import AppKit
import Observation

/// "窗口管理"这个工具的全部状态：每个动作的快捷键、授权情况，以及快捷键按下后去摆窗口。
@MainActor
@Observable
final class WindowManagerStore {
    /// 每个动作设的快捷键；没设的动作不在里面。默认一个都不设，免得和用户已装的其他工具抢键。
    private(set) var combos: [WindowAction: ShortcutBindings] = [:]
    private(set) var registrations: [WindowAction: HotKeyCenter.Registration] = [:]
    /// 用户是否已经给 Penknife"辅助功能"授权。没有它挪不了别的应用的窗口。
    private(set) var accessibilityGranted = false

    @ObservationIgnored private let settingsURL: URL
    /// 正在摆放窗口。全屏窗口换显示器要一两秒，这期间再按快捷键不理会，免得两次操作打架。
    @ObservationIgnored private var isMoving = false

    private struct Settings: Codable {
        /// 动作名 → 快捷键。用动作名当键，以后增减动作时旧设置仍然读得出来。
        var combos: [String: ShortcutBindings]
    }

    init() {
        settingsURL = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Toolbox", isDirectory: true)
            .appendingPathComponent("window-manager.json")
        if let data = try? Data(contentsOf: settingsURL),
           let settings = try? JSONDecoder().decode(Settings.self, from: data) {
            for (name, combo) in settings.combos {
                if let action = WindowAction(rawValue: name) {
                    combos[action] = combo
                }
            }
        }
        refreshPermission()
        for action in WindowAction.allCases where combos[action] != nil { register(action) }
    }

    // MARK: - 快捷键

    /// 给某个动作设快捷键；传 nil 是清掉。
    func setCombo(_ combo: ShortcutBindings?, for action: WindowAction) {
        combos[action] = combo
        saveSettings()
        register(action)
    }

    private func register(_ action: WindowAction) {
        registrations[action] = HotKeyCenter.shared.update(
            registrations[action], to: combos[action],
            owner: { String(localized: "窗口管理 · \(action.title)") }
        ) { [weak self] in
            self?.perform(action)
        }
    }

    private func saveSettings() {
        do {
            try FileManager.default.createDirectory(
                at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            var stored: [String: ShortcutBindings] = [:]
            for (action, combo) in combos {
                stored[action.rawValue] = combo
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(Settings(combos: stored)).write(to: settingsURL, options: .atomic)
        } catch {
            Log.info("保存窗口管理设置失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 授权

    func refreshPermission() {
        accessibilityGranted = KeySender.isTrusted
    }

    /// 让系统弹出授权提示，并打开系统设置里的对应页面。
    func requestPermission() {
        KeySender.promptForTrust()
        KeySender.openAccessibilitySettings()
    }

    // MARK: - 摆窗口

    /// 对当前最前面的窗口执行一个动作。快捷键按下时调用。
    func perform(_ action: WindowAction) {
        refreshPermission()
        guard accessibilityGranted else {
            Toast.show(
                "摆放窗口需要“辅助功能”授权。\n请在 系统设置 › 隐私与安全性 › 辅助功能 里打开 Penknife。",
                seconds: 5
            )
            return
        }

        guard !isMoving else { return }
        isMoving = true
        Task {
            let outcome = await WindowMover.perform(action)
            isMoving = false
            report(outcome)
        }
    }

    private func report(_ outcome: WindowMover.Outcome) {
        switch outcome {
        case .done:
            break
        case .noWindow:
            Toast.show("没有找到可以摆放的窗口")
        case .fullScreen:
            Toast.show("这个窗口正处于全屏状态，先退出全屏再摆放")
        case .fullScreenNotRestored:
            Toast.show("窗口已经挪过去了，但没能重新进入全屏")
        case .singleDisplay:
            Toast.show("现在只接了一块显示器")
        case .refused:
            Toast.show("这个窗口不允许被移动")
        }
    }
}
