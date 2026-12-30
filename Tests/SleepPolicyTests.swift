import Foundation

// swiftc -swift-version 6 Toolbox/Tools/Sleep/SleepPolicy.swift Tests/SleepPolicyTests.swift -o build/SleepPolicyTests && build/SleepPolicyTests
@main
struct SleepPolicyTests {
    static func main() throws {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000.125)
        let open = SleepSensors(ac: true, closed: false, external: false, lit: true)
        var closed = open
        closed.closed = true
        var plan = SleepPlan()
        func actions(_ sensors: SleepSensors, at date: Date = start, ended: Date? = nil) -> SleepPlan.Actions {
            plan.actions(for: sensors, at: date, ended: ended)
        }
        let off = SleepPlan.Actions()
        let dark = SleepPlan.Actions(armLid: true, preventIdle: true, darken: true)
        precondition(actions(open) == off && actions(closed) == off)
        plan.startedAt = start
        precondition(actions(open) == .init(armLid: true) && actions(closed) == dark)

        // 仅关内屏。外屏存在、已熄屏或读不到显示状态时仍然保持系统唤醒。
        for (external, lit): (Bool?, Bool?) in [(true, true), (nil, true), (false, nil), (false, false)] {
            let sensors = SleepSensors(ac: true, closed: true, external: external, lit: lit)
            precondition(actions(sensors) == .init(armLid: true, preventIdle: true))
        }
        plan.scope = .both
        precondition(actions(open) == .init(armLid: true, preventIdle: true))
        plan.keepScreenOn = true
        precondition(actions(open) == .init(armLid: true, preventIdle: true, keepDisplay: true))
        precondition(actions(closed) == dark)
        plan.scope = .open
        precondition(actions(open) == .init(preventIdle: true, keepDisplay: true) && actions(closed) == off)
        for scope in SleepPlan.Scope.allCases {
            plan.scope = scope
            for (ac, lid): (Bool?, Bool?) in [(false, true), (false, false), (nil, true), (nil, false), (true, nil)] {
                precondition(actions(.init(ac: ac, closed: lid, external: false, lit: true)) == off)
            }
        }

        // 拔电后，只有“每次接电”会在重新接电时自动生效。
        for duration in SleepPlan.Duration.allCases {
            plan = SleepPlan(duration: duration, startedAt: start)
            precondition(!plan.shouldEnd(at: start, ac: nil))
            let ends = plan.shouldEnd(at: start, ac: false)
            precondition(ends == (duration != .always))
            let ended = ends ? start : nil
            precondition(actions(closed, ended: ended) == (ends ? off : dark))
            if duration.rawValue > 0 {
                let deadline = start.addingTimeInterval(Double(duration.rawValue * 60))
                precondition(plan.deadline == deadline && actions(closed, at: deadline - 1) == dark)
                precondition(actions(closed, at: deadline) == off && plan.shouldEnd(at: deadline, ac: true))
            } else {
                precondition(plan.deadline == nil && actions(closed, at: start + 86_400) == dark)
            }
        }

        checkLidSwitch()

        // 复用同一计划文件重启，已结束的任务不能误恢复，也不能拦住用户下一次手动启动。
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = folder.appending(path: "plan.json"), status = folder.appending(path: "status.json")
        let report = SleepReport(sensors: closed, ended: start, appliedPlan: plan)
        try SleepFiles.save(plan, to: settings)
        try SleepFiles.save(report, to: status)
        plan = try SleepFiles.read(SleepPlan.self, at: settings)
        let restored = try SleepFiles.read(SleepReport.self, at: status)
        precondition(restored == report && plan == restored.appliedPlan && actions(closed, ended: restored.ended) == off)
        plan.startedAt = start + 10
        precondition(actions(closed, at: start + 10, ended: restored.ended) == dark)
        print("SleepPolicyTests passed")
    }

    /// 模拟一台 Mac：“合盖不睡”只有一个开关，系统和后台程序都在用。
    /// 系统只在自己的判断有变化时才动它，和 powerd 的做法一样。
    struct FakeMac {
        var sensors: SleepSensors
        /// 系统认不认这块显示器。少数特殊的显示器，系统不把它算作外接显示器。
        var systemSeesDisplay = true
        var isOn = false
        var systemWants = false
        var lid = LidSwitch()
        var sleeps = 0

        init(_ sensors: SleepSensors, systemSeesDisplay: Bool = true) {
            self.sensors = sensors
            self.systemSeesDisplay = systemSeesDisplay
            change(sensors)
        }

        mutating func change(_ new: SleepSensors, wanted: Bool = false) {
            sensors = new
            let wants = new.ac == true && new.external == true && systemSeesDisplay
            if wants != systemWants { systemWants = wants; isOn = wants }
            run(wanted: wanted)
        }

        /// 后台程序看一次情况，按规则动开关。开关关着、盖子合着，电脑就睡了。
        mutating func run(wanted: Bool) {
            let step = lid.step(wanted: wanted, sensors: sensors)
            if let on = step.set { isOn = on }
            lid = step.next
            if sensors.closed == true && !isOn { sleeps += 1 }
        }
    }

    static func checkLidSwitch() {
        let desk = SleepSensors(ac: true, closed: true, external: true, lit: false)
        var bag = desk, unplugged = desk, noDisplay = desk, lidOpen = desk
        bag.ac = false; bag.external = false
        unplugged.ac = false
        noDisplay.external = false
        lidOpen.closed = false

        // 2026-12-30 的真实情况：合着盖子接显示器，后台程序停掉时电脑不能睡。
        var mac = FakeMac(desk)
        precondition(mac.isOn, "没装这个软件时，系统自己就让它开着")
        mac.run(wanted: true)
        mac.run(wanted: false)
        precondition(mac.isOn && mac.sleeps == 0 && mac.lid == LidSwitch(handedOver: true))
        // 之后拔掉显示器或电源，开关要关上，后台程序也没有剩下的事。
        for next in [bag, unplugged, noDisplay] {
            var later = mac
            later.change(next)
            precondition(!later.isOn && later.lid == LidSwitch())
        }

        // 开着盖子关掉防休眠，再合上盖子，外接显示器也要照常能用。
        mac = FakeMac(lidOpen)
        mac.run(wanted: true)
        mac.run(wanted: false)
        mac.change(desk)
        precondition(mac.isOn && mac.sleeps == 0)

        // 系统不认的显示器：撤掉时不黑屏，拔掉后由后台程序关上，不会合着盖子在包里一直不睡。
        mac = FakeMac(desk, systemSeesDisplay: false)
        mac.run(wanted: true)
        let before = mac.sleeps
        mac.run(wanted: false)
        precondition(mac.isOn && mac.sleeps == before)
        mac.change(bag)
        precondition(!mac.isOn && mac.lid == LidSwitch())

        // 没接显示器时照旧：撤掉就关上。读不到显示器情况时也关上。
        for external: Bool? in [false, nil] {
            mac = FakeMac(SleepSensors(ac: true, closed: false, external: external, lit: true))
            mac.run(wanted: true)
            precondition(mac.isOn)
            mac.run(wanted: false)
            precondition(!mac.isOn && mac.lid == LidSwitch())
        }

        // 撤掉以后又打开，回到正常的生效状态。从没打开过时不碰开关。
        mac = FakeMac(desk)
        mac.run(wanted: true)
        mac.run(wanted: false)
        mac.run(wanted: true)
        precondition(mac.isOn && mac.lid == LidSwitch(armed: true))
        precondition(LidSwitch().step(wanted: false, sensors: desk).set == nil)
        precondition(LidSwitch().step(wanted: false, sensors: bag).set == nil)

        // 状态要能存下来，后台程序重启后接着管；旧版的状态文件也读得出。
        var report = SleepReport()
        report.lid = LidSwitch(handedOver: true)
        precondition(report.released && report.mustKeepRunning)
        let data = try! JSONEncoder().encode(report)
        precondition(try! JSONDecoder().decode(SleepReport.self, from: data).lid == LidSwitch(handedOver: true))
        var old = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        old["lidHandedOver"] = nil
        let oldData = try! JSONSerialization.data(withJSONObject: old)
        precondition(try! JSONDecoder().decode(SleepReport.self, from: oldData).lid == LidSwitch())
    }
}
