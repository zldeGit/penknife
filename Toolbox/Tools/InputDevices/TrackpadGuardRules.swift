import Foundation

/// 保护区的形状。都以触控板的上角为顶点，宽和高沿用同一组设置。
enum TrackpadCornerShape: String, Codable, Sendable {
    case rectangle, sector, triangle
}

struct TrackpadGuardSettings: Codable, Equatable, Sendable {
    var enabled = false
    var selectedIDs: Set<String> = []
    var widthPercent = 20
    var heightPercent = 30
    var delayMilliseconds = 300

    mutating func normalize() {
        widthPercent = min(45, max(5, widthPercent))
        heightPercent = min(80, max(5, heightPercent))
        delayMilliseconds = min(1000, max(100, delayMilliseconds))
    }

    // 老版只有打字保护，缺少此字段时沿用原来的触发方式。
    private(set) var fullTime: Bool? = nil
    var alwaysProtect: Bool {
        get { fullTime == true }
        set { fullTime = newValue }
    }

    // 老版只有矩形，缺少此字段时仍按矩形处理。
    private(set) var cornerShape: TrackpadCornerShape? = nil
    var shape: TrackpadCornerShape {
        get { cornerShape ?? .rectangle }
        set { cornerShape = newValue == .rectangle ? nil : newValue }
    }

    func contains(x: Float, y: Float) -> Bool {
        // MultitouchSupport 原点在左下角，和 SwiftUI 的纵坐标方向相反。
        // 掌根贴着玻璃边界时，允许触点中心略超出标称范围，不扩大向内的保护宽度。
        guard (-0.02...1.02).contains(x) && (0...1.02).contains(y)
            && (x <= Float(widthPercent) / 100 || x >= Float(100 - widthPercent) / 100)
            && y >= Float(100 - heightPercent) / 100
        else { return false }
        // 离上角的横向、纵向距离，各占保护区宽、高的几成。略微越界的触点按贴边算。
        let across = max(0, min(x, 1 - x)) * 100 / Float(widthPercent)
        let down = max(0, 1 - y) * 100 / Float(heightPercent)
        return switch shape {
        case .rectangle: true
        case .sector: across * across + down * down <= 1
        case .triangle: across + down <= 1
        }
    }
}

/// 触控板按设备报告手指，系统随后才合并成指针、滚动、手势等事件。
/// 从第一根手指落下到最后一根抬起为一段。命中后不能因为超时、移出边界或多指加入而重新放行。
struct TrackpadGuardRules: Sendable {
    typealias Contact = ThreeFingerTapRecognizer.Contact
    enum Button: Sendable { case left, right, other }
    enum Outcome: Sendable, Equatable {
        case protectedContact, blocked, continuation, outsideWindow, sourceMismatch, synthetic, ambiguous, movedIn
    }

    private struct Touch: Sendable {
        let began: Double
        let startedInCorner: Bool
        var currentCorner: Bool
        var last: Double
        var checked: Double
        var movement: Double
        var x: Float
        var y: Float
        var ended: Double?
        var blocked = false
    }

    private struct Press: Sendable {
        let button: Button
        let number: Int64
        let deviceID: UInt64
        let began: Double
        let consumedDown: Bool
        var blocked: Bool
    }

    private var settings = TrackpadGuardSettings()
    private var devices: [UInt64: TrackpadDevice] = [:]
    private var touches: [UInt64: Touch] = [:]
    private var presses: [Int64: Press] = [:]
    private var lastKey: Double = -.infinity
    private var scrollTail: (id: UInt64, time: Double, blocked: Bool)?
    private(set) var protectedCount = 0
    private(set) var outcome: Outcome?

    @discardableResult
    mutating func configure(_ settings: TrackpadGuardSettings, devices: [TrackpadDevice]) -> Bool {
        let online = Dictionary(devices.map { ($0.touchID, $0) }, uniquingKeysWith: { first, _ in first })
        guard self.settings != settings || self.devices != online else { return false }
        let changed = settings != self.settings
        self.settings = settings
        self.devices = online
        if !settings.enabled { reset(); return true }
        touches = touches.filter { !changed && online[$0.key] != nil }
        // 已吞掉的按下需要配对，调整滑块时不能把一半操作交给前台。
        presses = presses.filter { online[$0.value.deviceID] != nil }
        scrollTail = nil
        outcome = nil
        return true
    }

    mutating func reset() {
        outcome = nil
        touches.removeAll(keepingCapacity: true)
        presses.removeAll(keepingCapacity: true)
        lastKey = -.infinity
        scrollTail = nil
    }

    private func typing(now: Double, sinceKey: Double) -> Bool {
        let delay = Double(settings.delayMilliseconds) / 1000
        return settings.alwaysProtect || (0...delay).contains(now - lastKey)
            || (0...delay).contains(sinceKey)
    }

    /// 先搭上手掌，再按键，即使暂时没有新触点帧也立即接管。
    mutating func key(now: Double) {
        guard settings.enabled else { return }
        lastKey = now
        for (id, touch) in touches where touch.ended == nil && !touch.blocked
            && (touch.currentCorner || touch.startedInCorner) {
            protect(id)
        }
        // 角落滚动已经进入惯性时，按键只终止剩余滚动，不反向补偿已滚过的距离。
        if let tail = scrollTail, (0...0.45).contains(now - tail.time) {
            scrollTail?.blocked = true
        }
    }

    private mutating func protect(_ id: UInt64) {
        guard let touch = touches[id], !touch.blocked else { return }
        touches[id]?.blocked = true
        protectedCount += 1
        outcome = .protectedContact
        // 若按下早于首帧，或开始打字时已经按住，从现在起接管后续拖动。
        // 在触点到达时配对，不能等到几秒后的首个拖动才检查 80ms 的先后关系。
        for (number, press) in presses where press.deviceID == id && press.began >= touch.began - 0.08 {
            presses[number]?.blocked = true
        }
    }

    /// 返回值也用于阻止 Penknife 自己的三指轻点快捷键，含最后一帧。
    @discardableResult
    mutating func frame(deviceID: UInt64, contacts: [Contact], now: Double,
                        sinceKey: @autoclosure () -> Double = .infinity) -> Bool {
        guard settings.enabled, let device = devices[deviceID] else { return false }
        let selected = settings.selectedIDs.contains(device.id)
        var first: Contact?
        var corner = false
        for contact in contacts where contact.state == 3 || contact.state == 4 {
            if first == nil { first = contact }
            if selected && settings.contains(x: contact.x, y: contact.y) { corner = true; break }
        }
        guard let first else {
            guard let previous = touches[deviceID], previous.ended == nil else { return false }
            touches[deviceID]?.ended = now
            return previous.blocked
        }
        if var previous = touches[deviceID], previous.ended == nil, now >= previous.last {
            // 没有设备编号的指针移动需有触点位移佐证。手掌静放时尽量不影响外接鼠标。
            if abs(first.x - previous.x) > 0.0005 || abs(first.y - previous.y) > 0.0005 {
                previous.movement = now
                previous.x = first.x
                previous.y = first.y
            }
            // 两种模式只决定何时启用保护。触点首次进入任一角落时立即检查，
            // 包括从中间滑入、第二/第三根手指落到角落和双手交替接触。
            var arm = lastKey >= previous.began && lastKey > previous.last
            if !previous.blocked && corner && !previous.currentCorner {
                arm = arm || settings.alwaysProtect || typing(now: now, sinceKey: sinceKey())
            }
            // 按键通知暂时缺失时，仅对尚未接管的角落接触检查按键间隔。
            if !previous.blocked && (previous.startedInCorner || (corner && previous.currentCorner))
                && now - previous.checked >= 0.08 {
                let age = sinceKey()
                arm = arm || (age >= 0 && age <= now - previous.checked)
                previous.checked = now
            }
            previous.last = now
            previous.currentCorner = corner
            touches[deviceID] = previous
            if !previous.blocked && (corner || previous.startedInCorner) && arm { protect(deviceID) }
        } else {
            if scrollTail?.id == deviceID { scrollTail = nil }
            touches[deviceID] = Touch(began: now, startedInCorner: corner, currentCorner: corner,
                                      last: now, checked: now, movement: now, x: first.x, y: first.y)
            if corner && typing(now: now, sinceKey: sinceKey()) { protect(deviceID) }
        }
        return touches[deviceID]?.blocked == true
    }

    private func deviceID(_ sender: UInt64) -> UInt64? {
        devices.first { $0.value.senderIDs.contains(sender) }?.key
    }

    private func recentTouch(sender: UInt64?, now: Double, tail: Double = 0) -> UInt64? {
        var candidate: UInt64?
        for (id, touch) in touches {
            if let sender, devices[id]?.senderIDs.contains(sender) != true { continue }
            if let end = touch.ended {
                guard tail > 0, (0...tail).contains(now - end) else { continue }
            } else if sender == nil {
                // 没有来源编号时必须有近期的唯一触点，避免旧接触误伤鼠标。
                guard (0...0.12).contains(now - touch.last) else { continue }
            }
            guard candidate == nil else { return nil }
            candidate = id
        }
        return candidate
    }

    // 硬件先送来按下时，仅所选设备缺少首帧才需要等候。
    func needsFrame(sender: UInt64?, now: Double, sinceKey: Double) -> UInt64? {
        guard settings.enabled, let sender, let id = deviceID(sender), let device = devices[id],
              settings.selectedIDs.contains(device.id), typing(now: now, sinceKey: sinceKey) else { return nil }
        // 上一个已离场的落点不一定属于这一次按下，尤其是从中间移到按钮后再点角落。
        if hasActiveContact(id) { return nil }
        return id
    }

    func hasActiveContact(_ id: UInt64) -> Bool {
        guard let touch = touches[id] else { return false }
        return touch.ended == nil
    }

    func hasCorner(at now: Double) -> Bool {
        touches.values.contains { ($0.currentCorner || $0.blocked) && (0...0.12).contains(now - ($0.ended ?? $0.last)) }
    }

    var hasProtectedInput: Bool {
        touches.values.contains(where: { $0.blocked && $0.ended == nil })
    }

    var protectsWhileTyping: Bool { !settings.alwaysProtect }

    func blocksMotion(sender: UInt64?, now: Double) -> Bool {
        guard let id = recentTouch(sender: sender, now: now), let touch = touches[id], touch.blocked else { return false }
        return sender != nil || now - touch.movement <= 0.06
    }

    func blocksGesture(sender: UInt64?, now: Double) -> Bool {
        // 系统可能在最后一个离场帧之后才送出手势的结束事件。
        guard let id = recentTouch(sender: sender, now: now, tail: 0.10) else { return false }
        return touches[id]?.blocked == true
    }

    /// 连续滚动的惯性在抬手后仍会送达，不应用于普通滚轮或下次正常滚动。
    mutating func scroll(sender: UInt64?, now: Double, momentum: Int64) -> Bool {
        if momentum != 0 {
            guard let tail = scrollTail else { return false }
            if let sender, devices[tail.id]?.senderIDs.contains(sender) != true { return false }
            if sender == nil && touches.contains(where: { $0.key != tail.id && $0.value.ended == nil }) {
                scrollTail = nil
                return false
            }
            let matched = (0...0.45).contains(now - tail.time)
            scrollTail = matched && momentum != 3 ? (tail.id, now, tail.blocked) : nil
            return matched && tail.blocked
        }
        guard let id = recentTouch(sender: sender, now: now, tail: 0.10),
              let touch = touches[id], touch.blocked || touch.startedInCorner || touch.currentCorner else {
            scrollTail = nil
            return false
        }
        scrollTail = (id, now, touch.blocked)
        return touch.blocked
    }

    mutating func down(number: Int64, sender: UInt64?, now: Double, sinceKey: Double,
                       button: Button = .left, receivedAt: Double? = nil) -> Bool {
        outcome = nil
        presses[number] = nil
        guard settings.enabled else { return false }
        // 本机启用轻点拖移时，抬手后二百多毫秒才收到对应的按下。
        // 只对 HID 明确匹配的设备放宽离场时限。另一块板、鼠标和新接触不继承旧落点。
        // 等首帧耗费的时间不能缩短离场判定窗口。
        let arrival = receivedAt ?? now
        let id = recentTouch(sender: sender, now: now, tail: sender == nil ? 0.075 : 0.4 + max(0, now - arrival))
        guard let pad = id ?? sender.flatMap(deviceID), let device = devices[pad],
              settings.selectedIDs.contains(device.id) else {
            if hasCorner(at: now) { outcome = sender == nil ? .ambiguous : .sourceMismatch }
            return false
        }
        var blocked = false
        if let id, let touch = touches[id] {
            let typedDuring = sinceKey >= 0 && sinceKey <= now - touch.began
            if touch.ended == nil && !touch.blocked && touch.startedInCorner
                && (typing(now: now, sinceKey: sinceKey) || typedDuring) {
                protect(id)
            }
            blocked = touches[id]?.blocked == true
            if blocked { outcome = .blocked }
            else if touch.currentCorner { outcome = touch.startedInCorner ? .outsideWindow : .movedIn }
        }
        // 一个设备的同一按键只保留最近一次按下。其他设备的点击不能冲掉配对。
        presses = presses.filter { $0.value.button != button || $0.value.deviceID != pad }
        presses[number] = Press(button: button, number: number, deviceID: pad, began: now,
                                consumedDown: blocked, blocked: blocked)
        return blocked
    }

    private func matchingPress(_ button: Button, sender: UInt64?) -> Press? {
        var match: Press?
        for press in presses.values where press.button == button {
            if let sender, devices[press.deviceID]?.senderIDs.contains(sender) != true { continue }
            guard match == nil else { return nil }
            match = press
        }
        return match
    }

    mutating func drag(sender: UInt64?, now: Double, button: Button = .left) -> Bool {
        if let press = matchingPress(button, sender: sender) {
            if press.blocked {
                if !press.consumedDown { outcome = .continuation }
                return true
            }
            return false
        }
        // 打字前就已经按下、未收到配套 down 的拖动，也按正在保护的接触过滤。
        return blocksMotion(sender: sender, now: now)
    }

    var guardingPressure: Bool { presses.values.contains { $0.button == .left && $0.blocked } }
    func pressure(sender: UInt64?) -> Bool {
        guard let press = matchingPress(.left, sender: sender), press.blocked else { return false }
        if sender == nil && touches.contains(where: { $0.key != press.deviceID && $0.value.ended == nil }) {
            return false
        }
        return true
    }

    mutating func up(number: Int64, button: Button = .left) -> Bool {
        guard let press = presses[number], press.button == button else { return false }
        presses[number] = nil
        // 已经交给应用的按下必须收到一次松开，避免系统卡在拖动状态。
        return press.consumedDown
    }
}
