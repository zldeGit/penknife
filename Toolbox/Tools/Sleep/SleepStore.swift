import AppKit
import Observation
import ServiceManagement

/// Penknife 写入计划。实际电源状态和执行结果由包内的用户登录项回报。
@Observable @MainActor
final class SleepStore {
    private(set) var plan = SleepPlan()
    private(set) var report = SleepReport()
    private(set) var combo: ShortcutBindings?
    private(set) var registration: HotKeyCenter.Registration?
    private(set) var needsApproval = false
    private(set) var running = false
    private(set) var failure: String?
    @ObservationIgnored private let service = SMAppService.agent(plistName: SleepFiles.label + ".plist")
    @ObservationIgnored private let shortcutKey = "sleep.shortcut"
    @ObservationIgnored private let pathKey = "sleep.registeredPath"
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var check: Task<Void, Never>?
    @ObservationIgnored private var cleanup: Task<Void, Never>?

    init() {
        if FileManager.default.fileExists(atPath: SleepFiles.plan.path) {
            do { plan = try SleepFiles.read(SleepPlan.self, at: SleepFiles.plan) }
            catch { failure = String(localized: "设置读取失败。重新选择规则后可以保存。") }
        }
        if let data = UserDefaults.standard.data(forKey: shortcutKey) {
            combo = try? JSONDecoder().decode(ShortcutBindings.self, from: data)
        }
        registerShortcut()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: SleepFiles.statusChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
        guard enabled && !needsApproval else { return }
        // 合着盖子又没接外接显示器时，电脑全靠后台程序撑着，一换就会睡着，留到下次打开再换。
        let mustStayRunning = running && report.sensors.closed == true && !LidSwitch.systemNeedsIt(report.sensors)
        if service.status == .enabled, !mustStayRunning,
           UserDefaults.standard.string(forKey: pathKey) != Bundle.main.bundlePath {
            // 应用改过名或挪过位置：系统登记的还是旧地方的后台程序，撤掉重新登记。
            Task {
                do { try await service.unregister() }
                catch { Log.info("撤掉旧位置的防休眠登录项失败：\(error.localizedDescription)") }
                synchronize()
            }
        } else {
            synchronize()
        }
    }

    var enabled: Bool { plan.isEnabled(at: Date(), ended: report.ended) }

    var status: String {
        if failure != nil { return String(localized: "设置需要检查") }
        guard enabled else {
            if !report.released { return String(localized: "正在恢复系统设置…") }
            return plan.startedAt == nil ? String(localized: "跟随系统设置") : String(localized: "本次已结束")
        }
        if needsApproval { return String(localized: "等待后台运行授权") }
        guard running, report.appliedPlan == plan else { return String(localized: "正在应用设置…") }
        if report.problem != nil { return String(localized: "控制未生效") }
        if report.sensors.ac == false { return String(localized: "使用电池 · 等待接电") }
        if report.sensors.ac == nil { return String(localized: "电源状态未知") }
        if report.idleHeld { return report.displayHeld ? String(localized: "已接电 · 屏幕常亮") : String(localized: "已接电 · 保持唤醒") }
        return report.armed ? String(localized: "已接电 · 等待合盖") : String(localized: "已接电 · 等待开盖")
    }

    var warning: String? {
        if let failure { return failure }
        if !enabled { return report.released ? nil : report.problem }
        if needsApproval { return String(localized: "请在“登录项与扩展”里允许 Penknife 在后台运行。") }
        return report.appliedPlan == plan ? report.problem : nil
    }

    func refresh() {
        if let current = try? SleepFiles.read(SleepReport.self, at: SleepFiles.report) {
            report = current
        }
        needsApproval = service.status == .requiresApproval
        running = service.status == .enabled && report.pid > 0 && kill(report.pid, 0) == 0
        if running && report.appliedPlan == plan && failure == Self.timeout { failure = nil }
        if report.released && failure == Self.notReleased { failure = nil }
        if !enabled, service.status == .enabled, !report.mustKeepRunning, cleanup == nil {
            // 临时任务合盖拔电后，留出 2 秒让后台完成睡眠复核。
            cleanup = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard let self, !Task.isCancelled else { return }
                self.cleanup = nil
                guard !self.enabled && !self.report.mustKeepRunning && self.service.status == .enabled else { return }
                self.unregister()
            }
        }
    }

    func change(_ edit: (inout SleepPlan) -> Void) {
        let wasOn = enabled
        var next = plan
        edit(&next)
        if !wasOn { next.startedAt = nil }
        else if next.duration != plan.duration { next.startedAt = Date() }
        save(next)
    }

    func setEnabled(_ on: Bool, duration: SleepPlan.Duration? = nil) {
        var next = plan
        if let duration { next.duration = duration }
        next.startedAt = on ? Date() : nil
        save(next)
    }

    private func save(_ next: SleepPlan) {
        do {
            try SleepFiles.save(next, to: SleepFiles.plan)
            plan = next
            failure = nil
            synchronize()
        } catch {
            failure = String(localized: "保存失败。\(error.localizedDescription)")
        }
    }

    func retry() { save(plan) }

    func showLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    private static let timeout = String(localized: "后台工具没有回报新状态，请检查登录项后重试。")
    private static let notReleased = String(localized: "尚未确认恢复睡眠，请重试。")

    private func unregister() {
        do {
            try service.unregister()
            running = false
        } catch {
            failure = String(localized: "关闭失败。\(error.localizedDescription)")
        }
    }

    private func synchronize() {
        check?.cancel()
        cleanup?.cancel()
        cleanup = nil
        let center = DistributedNotificationCenter.default()
        do {
            if enabled {
                // 首次启动时，后台项目数据库里还没有这一条记录。
                let status = service.status
                if status == .notRegistered || status == .notFound {
                    try service.register()
                    UserDefaults.standard.set(Bundle.main.bundlePath, forKey: pathKey)
                }
                refresh()
                guard !needsApproval else { return }
                center.postNotificationName(SleepFiles.settingsChanged, object: nil, userInfo: nil,
                                            deliverImmediately: true)
                check = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled, let self else { return }
                    self.refresh()
                    if self.enabled && !self.needsApproval &&
                        (!self.running || self.report.appliedPlan != self.plan) {
                        self.failure = Self.timeout
                    }
                }
            } else if service.status == .enabled || service.status == .requiresApproval {
                center.postNotificationName(SleepFiles.settingsChanged, object: nil, userInfo: nil,
                                            deliverImmediately: true)
                if service.status == .requiresApproval || (report.released && !running) {
                    unregister()
                } else {
                    // 等待后台确认已清除合盖标志，避免在它执行恢复前终止进程。
                    check = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(3))
                        guard !Task.isCancelled, let self, !self.enabled else { return }
                        self.refresh()
                        if !self.report.released {
                            self.failure = Self.notReleased
                        }
                    }
                }
            }
        } catch {
            refresh()
            Log.info("防休眠登录项注册状态 \(service.status.rawValue)，\(error)")
            if !needsApproval {
                let reason = error.localizedDescription
                failure = enabled ? String(localized: "启用失败。\(reason)") : String(localized: "关闭失败。\(reason)")
            }
        }
    }

    func setShortcut(_ value: ShortcutBindings?) {
        combo = value
        if let value, let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: shortcutKey)
        } else {
            UserDefaults.standard.removeObject(forKey: shortcutKey)
        }
        registerShortcut()
    }

    private func registerShortcut() {
        registration = HotKeyCenter.shared.update(registration, to: combo, owner: { String(localized: "防止休眠") }) { [weak self] in
            guard let self else { return }
            self.refresh()
            self.setEnabled(!self.enabled)
            if let warning = self.warning { Toast.show(verbatim: warning) }
            else if self.enabled { Toast.show("已开启接电防休眠 · \(self.plan.scope.title)") }
            else { Toast.show("已关闭接电防休眠") }
        }
    }
}
