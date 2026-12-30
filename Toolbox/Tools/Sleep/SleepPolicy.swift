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

/// “合盖不睡”是整台电脑共用的一个开关，macOS 自己也用它：接着电源和外接显示器时，系统会把它打开，
/// 这样合着盖子也能用外接显示器；拔掉其中一样时，系统再把它关上。
///
/// 系统只在自己的判断有变化时才去动这个开关。我们如果在它需要开着的时候关掉，它不会发现，电脑当场就睡。
/// 所以撤掉防休眠时要先看是不是系统也需要它开着。
struct LidSwitch: Equatable {
    /// 是我们让它开着的，防休眠正在生效。
    var armed = false
    /// 防休眠已经撤掉，但系统这时也需要它开着，所以没关。等系统不需要了，由我们关上。
    var handedOver = false

    /// 下一步怎么做。set 为 true 打开，false 关上，nil 不碰；动作成功后再换成 next。
    func step(wanted: Bool, sensors: SleepSensors) -> (set: Bool?, next: LidSwitch) {
        if wanted { return (true, LidSwitch(armed: true)) }
        guard armed || handedOver else { return (nil, self) }
        return Self.systemNeedsIt(sensors) ? (nil, LidSwitch(handedOver: true)) : (false, LidSwitch())
    }

    /// 读不到显示器或供电情况时按“不需要”算：宁可多睡一次，也不能让电脑合着盖子在包里一直不睡。
    static func systemNeedsIt(_ sensors: SleepSensors) -> Bool {
        sensors.ac == true && sensors.external == true
    }
}

/// 只有控制进程写状态，Penknife 只写计划。ended 对应已结束的那一次 startedAt。
struct SleepReport: Codable, Equatable {
    var sensors = SleepSensors()
    var ended: Date?
    var armed = false
    /// 见 LidSwitch.handedOver。旧版的状态文件里没有这一项，所以允许为空。
    var lidHandedOver: Bool?
    var idleHeld = false
    var displayHeld = false
    var problem: String?
    var lastClosure: Date?
    var darkConfirmed = false
    var pid: Int32 = 0
    var appliedPlan: SleepPlan?
    var released: Bool { !armed && !idleHeld && !displayHeld }
    /// 后台程序还有事没做完，不能撤掉。
    var mustKeepRunning: Bool { !released || lidHandedOver == true }
    var lid: LidSwitch {
        get { LidSwitch(armed: armed, handedOver: lidHandedOver == true) }
        set { armed = newValue.armed; lidHandedOver = newValue.handedOver ? true : nil }
    }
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
