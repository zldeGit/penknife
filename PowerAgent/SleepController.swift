import Foundation

/// 所有 IOKit 操作在同一线程执行。只在系统通知、规则变化和单次定时器时工作。
@MainActor
final class SleepController {
    private let hardware = PowerHardware()
    private var plan = SleepPlan()
    private var state = SleepReport()
    private var lastSaved: SleepReport?
    private var deadline: Timer?
    private var recheck: Timer?
    private var fallback: Timer?
    private var retry: Timer?
    private var releaseRetryDelay: TimeInterval = 2
    private var requestError: String?
    private var lastBlank: Date?
    private var isStopping = false
    private var observer: NSObjectProtocol?

    func start() throws {
        if let previous = try? SleepFiles.read(SleepReport.self, at: SleepFiles.report) {
            state.ended = previous.ended
            state.lastClosure = previous.lastClosure
            state.darkConfirmed = previous.darkConfirmed
            // 与普通电源断言不同，合盖标志可能在上个进程异常退出后留下。
            state.lid = previous.lid
        }
        state.pid = getpid()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: SleepFiles.settingsChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        try hardware.observe { [weak self] in self?.update() }
        reload()
    }

    private func reload() {
        do {
            plan = try SleepFiles.read(SleepPlan.self, at: SleepFiles.plan)
            requestError = nil
        } catch {
            plan = SleepPlan()
            requestError = agentText("无法读取防休眠设置，已请求恢复系统默认行为。")
        }
        update()
    }

    private func once(after delay: TimeInterval, _ handler: @escaping @MainActor () -> Void) -> Timer {
        Timer.scheduledTimer(withTimeInterval: max(0.05, delay), repeats: false) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }

    private func update(verify: Bool = false) {
        guard !isStopping else { return }
        let now = Date()
        let sensors = hardware.read()
        let old = state
        if plan.shouldEnd(at: now, ac: sensors.ac) { state.ended = plan.startedAt }
        let actions = plan.actions(for: sensors, at: now, ended: state.ended)
        let enabled = plan.isEnabled(at: now, ended: state.ended)
        state.sensors = sensors
        state.appliedPlan = plan
        state.problem = requestError
        if enabled && (sensors.ac == nil || sensors.closed == nil) {
            state.problem = agentText("无法确认电源或上盖状态，暂时按系统设置休眠。")
        }

        deadline?.invalidate()
        if enabled, let end = plan.deadline {
            deadline = once(after: end.timeIntervalSince(now)) { [weak self] in self?.update() }
        }
        // 释放失败时仍然尝试其余操作，以免拔电后某一项阻止恢复。
        func apply(_ name: String, _ action: () throws -> Void) {
            do { try action() }
            catch { state.problem = agentText("\(name)失败。\(error.localizedDescription)") }
        }
        apply(agentText("控制屏幕常亮")) {
            try hardware.setDisplayHold(actions.keepDisplay)
            state.displayHeld = actions.keepDisplay
        }
        apply(agentText("控制空闲睡眠")) {
            try hardware.setIdleHold(actions.preventIdle)
            state.idleHeld = actions.preventIdle
        }
        let lid = state.lid.step(wanted: actions.armLid, sensors: sensors)
        apply(agentText("控制合盖睡眠")) {
            if let on = lid.set { try hardware.setLidOverride(on) }
            state.lid = lid.next
        }

        if sensors.closed != true || sensors.ac != true {
            lastBlank = nil
        } else if actions.armLid {
            if old.sensors.closed != true || !old.armed || old.sensors.ac != true {
                state.lastClosure = now
                state.darkConfirmed = false
            }
            if sensors.lit == false { state.darkConfirmed = true }
            if actions.darken && now.timeIntervalSince(lastBlank ?? .distantPast) > 0.8 {
                // displaysleepnow 会关掉所有屏幕。发出命令前再看一次外屏、上盖和供电。
                let check = hardware.read()
                if plan.actions(for: check, at: Date(), ended: state.ended).darken {
                    lastBlank = now
                    apply(agentText("熄屏")) { try hardware.sleepDisplay() }
                }
            }
        }

        if sensors.closed != true || sensors.ac == true {
            fallback?.invalidate()
            fallback = nil
        } else if old.armed && !state.armed && sensors.closed == true {
            // 正常情况下内核已经重新评估合盖状态。仅在仍然合盖、未接外屏、
            // 确实使用电池且并未经历长时间睡眠时补一次请求。
            fallback = once(after: 2) { [weak self] in
                guard let self, Date().timeIntervalSince(now) < 7, !self.state.armed else { return }
                let check = self.hardware.read()
                guard check.closed == true, check.ac == false, check.external == false else { return }
                do { try self.hardware.sleepSystem() }
                catch {
                    self.state.problem = agentText("请求系统睡眠失败。\(error.localizedDescription)")
                    self.publish()
                }
            }
        }

        // 接电、切屏或合盖时 powerd 也可能改写合盖标志。稍后只复核一次。
        if !verify && (old.sensors != sensors || old.appliedPlan != plan || old.armed != state.armed) {
            recheck?.invalidate()
            recheck = once(after: 1.2) { [weak self] in self?.update(verify: true) }
        }
        // 断电后清除控制失败要继续尝试，已恢复时不做周期性检查。
        let needsRelease = state.lid != lid.next || (state.idleHeld && !actions.preventIdle) ||
            (state.displayHeld && !actions.keepDisplay)
        if needsRelease {
            if retry?.isValid != true {
                retry = once(after: releaseRetryDelay) { [weak self] in
                    self?.retry = nil
                    self?.update(verify: true)
                }
                releaseRetryDelay = min(30, releaseRetryDelay * 2)
            }
        } else {
            releaseRetryDelay = 2
            retry?.invalidate()
        }
        publish()
    }

    private func publish() {
        guard state != lastSaved else { return }
        do {
            try SleepFiles.save(state, to: SleepFiles.report)
            lastSaved = state
            DistributedNotificationCenter.default().postNotificationName(
                SleepFiles.statusChanged, object: nil, userInfo: nil, deliverImmediately: true)
        } catch {
            NSLog("无法写入防休眠状态 %@", error.localizedDescription)
        }
    }

    func stop() {
        isStopping = true
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        hardware.stopObserving()
        for timer in [deadline, recheck, retry, fallback] { timer?.invalidate() }
        try? hardware.setDisplayHold(false)
        try? hardware.setIdleHold(false)
        for attempt in 1...3 where state.lid != LidSwitch() {
            do {
                let lid = state.lid.step(wanted: false, sensors: hardware.read())
                if let on = lid.set { try hardware.setLidOverride(on) }
                state.lid = lid.next
                if lid.next.handedOver { break }
            } catch {
                if attempt == 3 { state.problem = agentText("恢复合盖睡眠失败。\(error.localizedDescription)") }
            }
        }
        if plan.duration != .always { state.ended = plan.startedAt }
        state.pid = 0
        state.idleHeld = false
        state.displayHeld = false
        publish()
    }
}
