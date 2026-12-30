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
}
