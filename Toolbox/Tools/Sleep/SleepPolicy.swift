import Foundation

/// 状态未知时不能代替用户决定供电、合盖或外屏状态。
struct SleepSensors: Codable, Equatable, Sendable {
    var ac: Bool?
    var closed: Bool?
    var external: Bool?
    var lit: Bool?
}

struct SleepPlan: Codable, Equatable, Sendable {
    enum Scope: String, Codable, CaseIterable {
        case closed, both, open

        var title: String {
            switch self {
            case .closed: String(localized: "仅合盖")
            case .both: String(localized: "开盖和合盖")
            case .open: String(localized: "仅开盖")
            }
        }
    }

    enum Duration: Int, Codable, CaseIterable {
        case always = 0, connection = -1, halfHour = 30, hour = 60, twoHours = 120, fourHours = 240, eightHours = 480

        var title: String {
            switch self {
            case .always: String(localized: "每次接电")
            case .connection: String(localized: "直到拔电")
            case .halfHour: String(localized: "30 分钟")
            default: String(localized: "\(rawValue / 60) 小时")
            }
        }
    }

    var scope: Scope = .closed
    var duration: Duration = .always
    var keepScreenOn = false
    /// nil 表示已关闭。仅重新开启、重设计时或更换时长时更新。
    var startedAt: Date?

    var deadline: Date? {
        guard duration.rawValue > 0 else { return nil }
        return startedAt?.addingTimeInterval(TimeInterval(duration.rawValue * 60))
    }

    func isEnabled(at now: Date, ended: Date?) -> Bool {
        guard let startedAt, startedAt != ended else { return false }
        return deadline.map { now < $0 } ?? true
    }

    /// 临时任务拔电即结束，重新接电不会悄悄续期。
    func shouldEnd(at now: Date, ac: Bool?) -> Bool {
        guard startedAt != nil else { return false }
        return (duration != .always && ac == false) || deadline.map { $0 <= now } == true
    }

    struct Actions: Equatable {
        var armLid = false
        var preventIdle = false
        var keepDisplay = false
        var darken = false
    }

    func actions(for sensors: SleepSensors, at now: Date, ended: Date?) -> Actions {
        guard isEnabled(at: now, ended: ended), sensors.ac == true,
              let closed = sensors.closed else { return Actions() }
        let active = closed ? scope != .open : scope != .closed
        // 系统在发出合盖通知时就检查标志，所以接电时要预先设置。
        return Actions(armLid: scope != .open, preventIdle: active,
                       keepDisplay: active && !closed && keepScreenOn,
                       darken: active && closed && sensors.external == false && sensors.lit == true)
    }
}

/// 只有控制进程写状态，工具箱只写计划。ended 对应已结束的那一次 startedAt。
struct SleepReport: Codable, Equatable {
    var sensors = SleepSensors()
    var ended: Date?
    var armed = false
    var idleHeld = false
    var displayHeld = false
    var problem: String?
    var lastClosure: Date?
    var darkConfirmed = false
    var pid: Int32 = 0
    var appliedPlan: SleepPlan?
    var released: Bool { !armed && !idleHeld && !displayHeld }
}

enum SleepFiles {
    static let label = "com.local.toolbox.sleep"
    static let settingsChanged = Notification.Name(label + ".settings")
    static let statusChanged = Notification.Name(label + ".status")
    static let directory = URL.applicationSupportDirectory.appending(path: "Toolbox")
    static let plan = directory.appending(path: "sleep.json")
    static let report = directory.appending(path: "sleep-status.json")

    static func save<Value: Encodable>(_ value: Value, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
    static func read<Value: Decodable>(_ type: Value.Type, at url: URL) throws -> Value {
        try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
}
