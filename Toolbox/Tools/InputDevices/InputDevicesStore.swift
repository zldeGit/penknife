import AppKit
import Observation

/// "键盘与鼠标"的设置和各项功能的开关。
@MainActor
@Observable
final class InputDevicesStore {
    private(set) var settings = Settings()
    /// 显示按键开着没有。故意不存盘：每次启动都是关的，免得忘了关，打字内容一直显示在屏幕上。
    private(set) var isShowingKeystrokes = false
    private(set) var registration: HotKeyCenter.Registration?
    private(set) var accessibilityGranted = false
    private(set) var clickFeedbackUnavailable = false
    private(set) var keyboards: [KeyboardDevice] = []
    private(set) var trackpads: [TrackpadDevice] = []
    private(set) var guardIssue: String?
    private(set) var guardCount = 0
    private(set) var blockedClicks = 0
    private(set) var guardResult: TrackpadGuardRules.Outcome?
    var guardSettings: TrackpadGuardSettings { settings.trackpadGuard ?? TrackpadGuardSettings() }
    private(set) var failedKeyboardIDs: Set<String> = []
    /// 被替代的旧工具还开着时要提醒：两边同时开会互相抵消。
    private(set) var scrollReverserIsRunning = false
    private(set) var hasKarabinerKeyboard = false

    struct Settings: Codable, Equatable {
        // 旧版设置文件没有这个字段。缺省开启，不影响已经保存的滚轮、改键等设置。
        private var clickFeedbackEnabled: Bool?
        var showsClickFeedback: Bool {
            get { clickFeedbackEnabled ?? true }
            set { clickFeedbackEnabled = newValue }
        }
        var reversesScroll = false
        var reversesHorizontal = true
        var reversesSoftwareScroll = false
        var swap = KeyboardSwapRules()
        var showsAllKeys = false
        var keystrokeCombo: ShortcutBindings?
        // 缺省关闭。旧版本没有这个字段，不能因升级丢失其他输入设置。
        var trackpadGuard: TrackpadGuardSettings?
    }

    @ObservationIgnored private let clicks = MouseClickFeedback()
    @ObservationIgnored private let scroll = ScrollReverser()
    @ObservationIgnored private let swapper = ModifierSwapper()
    @ObservationIgnored private let keystrokes = KeystrokeDisplay()
    @ObservationIgnored private var guardTap: TrackpadGuardTap?
    @ObservationIgnored private var monitoredPads: Set<UInt64>?
    @ObservationIgnored private let fileURL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Toolbox/input-devices.json")

    init() {
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode(Settings.self, from: data) {
            settings = saved
        }
        settings.trackpadGuard?.normalize()
        swapper.onKeyboardsChanged = { [weak self] in
            self?.refreshKeyboards()
            self?.refreshTrackpads()
        }
        swapper.onWriteFailures = { [weak self] failures in self?.failedKeyboardIDs = failures }
        swapper.startObserving()
        refreshKeyboards()
        accessibilityGranted = KeySender.isTrusted
        refreshTrackpads()
        apply()
        registerHotKey()
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.guardTap?.reset() }
            }
        }
        // 退出前把键盘恢复原样。
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.swapper.stop()
                self?.stopGuard()
            }
        }
    }

    func changeGuard(_ edit: (inout TrackpadGuardSettings) -> Void) {
        var updated = guardSettings
        edit(&updated)
        updated.normalize()
        guard updated != guardSettings else { return }
        let toggled = updated.enabled != guardSettings.enabled
        // 只接了一块触控板时直接选上，不用打开开关后再勾一次。
        if toggled && updated.enabled && updated.selectedIDs.isEmpty {
            let pads = TrackpadDevice.connected()
            if pads.count == 1 { updated.selectedIDs = [pads[0].id] }
        }
        settings.trackpadGuard = updated
        guardResult = nil
        if toggled {
            guardCount = 0
            blockedClicks = 0
            refreshTrackpads()
        } else {
            applyGuard()
        }
        save()
    }

    private func refreshTrackpads() {
        trackpads = guardSettings.enabled ? TrackpadDevice.connected() : []
        applyGuard()
    }

    private func applyGuard() {
        let options = guardSettings
        guardIssue = options.enabled && !accessibilityGranted
            ? String(localized: "未能开启角落保护，请检查辅助功能权限。") : nil
        guard options.enabled, accessibilityGranted,
              trackpads.contains(where: { options.selectedIDs.contains($0.id) })
        else { stopGuard(); return }

        if guardTap == nil {
            guard let tap = TrackpadGuardTap(onResult: { [weak self] result in
                guard let self, self.guardTap != nil else { return }
                if result == .blocked { self.blockedClicks += 1 }
                if result != .protectedContact { self.guardResult = result }
                if result == .protectedContact { self.guardCount += 1 }
            }) else {
                guardIssue = String(localized: "未能开启角落保护，请检查辅助功能权限。")
                return
            }
            guardTap = tap
            ThreeFingerTapMonitor.shared.setFrameObserver(.init(
                receive: { [weak tap] id, contacts in tap?.receive(id, contacts) ?? false },
                devicesChanged: { [weak self] ids in
                    guard let self else { return }
                    monitoredPads = ids
                    refreshTrackpads()
                },
                reset: { [weak tap] in tap?.reset() }
            ))
            return
        }
        let online = trackpads.filter { monitoredPads?.contains($0.touchID) == true }
        if guardTap?.configure(options, devices: online) != true {
            stopGuard()
            guardIssue = String(localized: "角落保护已停止，请检查辅助功能权限后重新开启。")
        } else if trackpads.contains(where: { options.selectedIDs.contains($0.id) && !online.contains($0) }) {
            guardIssue = String(localized: "部分所选触控板无法读取触点，请重新连接或重启 Penknife。")
        } else if !options.alwaysProtect && guardTap?.timingAvailable != true {
            guardIssue = String(localized: "无法监听按键，“打字时”的保护不会生效。请检查辅助功能权限，或改用“始终”。")
        }
    }

    private func stopGuard() {
        guard let guardTap else { return }
        guardTap.stop()
        self.guardTap = nil
        monitoredPads = nil
        ThreeFingerTapMonitor.shared.setFrameObserver(nil)
    }

    private func refreshKeyboards() {
        keyboards = swapper.connectedKeyboards()
        hasKarabinerKeyboard = swapper.hasKarabinerKeyboard
        if settings.swap.resolveLegacyModels(keyboards) { save() }
        swapper.update(settings.swap)
    }

    /// 改完马上生效并存盘。
    func change(_ edit: (inout Settings) -> Void) {
        let oldCombo = settings.keystrokeCombo
        let oldSwap = settings.swap
        edit(&settings)
        apply()
        if settings.swap != oldSwap { swapper.update(settings.swap) }
        if settings.keystrokeCombo != oldCombo { registerHotKey() }
        save()
    }

    private func apply() {
        updateClickFeedback()
        scroll.update(.init(
            horizontal: settings.reversesHorizontal, fromSoftware: settings.reversesSoftwareScroll
        ))
        if settings.reversesScroll {
            // 没授权时装不上，授权后窗口回到最前面会再试（见 refresh）。
            _ = scroll.start()
        } else {
            scroll.stop()
        }
        keystrokes.showsAllKeys = settings.showsAllKeys
    }

    private func updateClickFeedback() {
        if settings.showsClickFeedback {
            clickFeedbackUnavailable = !clicks.start()
        } else {
            clicks.stop()
            clickFeedbackUnavailable = false
        }
    }

    func setScreenshotActive(_ active: Bool) {
        clicks.isSuspended = active
    }

    func toggleKeystrokes() {
        if isShowingKeystrokes {
            keystrokes.stop()
            isShowingKeystrokes = false
            Toast.show("已停止显示按键")
        } else if keystrokes.start() {
            isShowingKeystrokes = true
            Toast.show("开始显示按键")
        } else {
            Toast.show("显示按键需要“辅助功能”授权。\n请在 系统设置 › 隐私与安全性 › 辅助功能 里打开 Penknife。", seconds: 5)
            KeySender.promptForTrust()
        }
    }

    /// 重新读授权、键盘列表、旧工具的状态。打开设置页、窗口回到最前面时调用。
    func refresh() {
        accessibilityGranted = KeySender.isTrusted
        if clickFeedbackUnavailable { updateClickFeedback() }
        refreshKeyboards()
        refreshTrackpads()
        scrollReverserIsRunning = !NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.pilotmoon.scroll-reverser").isEmpty
        if settings.reversesScroll, !scroll.isRunning { _ = scroll.start() }
    }

    private func registerHotKey() {
        registration = HotKeyCenter.shared.update(registration, to: settings.keystrokeCombo, owner: { String(localized: "显示按键") }) { [weak self] in
            self?.toggleKeystrokes()
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(settings).write(to: fileURL, options: .atomic)
        } catch {
            Log.info("保存键盘与鼠标设置失败：\(error.localizedDescription)")
        }
    }
}
