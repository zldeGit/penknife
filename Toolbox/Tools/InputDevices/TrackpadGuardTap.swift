import AppKit
import CoreGraphics
import Darwin
import Foundation
import os

/// 从点击上读取 HID 服务编号。部分系统生成的轻点没有底层事件。
private enum ClickSource {
    typealias CopyEvent = @convention(c) (CGEvent) -> Unmanaged<CFTypeRef>?
    typealias Sender = @convention(c) (CFTypeRef) -> UInt64
    private static let copyEvent = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventCopyIOHIDEvent")
        .map { unsafeBitCast($0, to: CopyEvent.self) }
    private static let sender = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOHIDEventGetSenderID")
        .map { unsafeBitCast($0, to: Sender.self) }

    static func id(of event: CGEvent) -> UInt64? {
        guard let sender, let hid = copyEvent?(event)?.takeRetainedValue() else { return nil }
        let value = sender(hid)
        return value == 0 ? nil : value
    }
}

/// 触点来自系统的多点触控回调。按键时机和需要拦截的事件共用一条独立运行循环。
/// 只有启用且有选中的设备在线才安装。关闭时先清空状态，再注销两个事件源。
final class TrackpadGuardTap: @unchecked Sendable {
    private let rules = OSAllocatedUnfairLock(initialState: TrackpadGuardRules())
    private let onResult: @MainActor @Sendable (TrackpadGuardRules.Outcome) -> Void
    private var port: CFMachPort?
    private var timingPort: CFMachPort?
    private var loop: CFRunLoop?
    // 所有 cursor 操作与触点、按键判断共用 rules 锁，避免停止后又异步隐藏。
    private var cursor = TrackpadCursor()
    // 仅当所选板先报按下、尚未报触点时使用。由 rules 锁保护，等待时不占锁。
    private var awaitingFrame: (id: UInt64, signal: DispatchSemaphore)?
    private var reportedDrag = false

    @MainActor var timingAvailable: Bool {
        guard let timingPort else { return false }
        return CFMachPortIsValid(timingPort) && CGEvent.tapIsEnabled(tap: timingPort)
    }

    @MainActor
    init?(onResult: @escaping @MainActor @Sendable (TrackpadGuardRules.Outcome) -> Void) {
        self.onResult = onResult
        let types: [CGEventType] = [
            .mouseMoved, .scrollWheel,
            .leftMouseDown, .leftMouseDragged, .leftMouseUp,
            .rightMouseDown, .rightMouseDragged, .rightMouseUp,
            .otherMouseDown, .otherMouseDragged, .otherMouseUp
        ]
        // 系统把多种手势封装在 29 中；30 在部分系统上还承载桌面切换。
        let gestures: NSEvent.EventTypeMask = [.gesture, .magnify, .rotate, .swipe, .smartMagnify, .pressure]
        let mask = types.reduce(CGEventMask(gestures.rawValue)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let info = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: guardClickCallback, userInfo: info
        ) else { return nil }
        port = tap
        // 独立的只读监听。只用按下和松开时刻，不读键码或字符，不改变按键。
        timingPort = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: CGEventMask(1) << CGEventType.keyDown.rawValue
                | CGEventMask(1) << CGEventType.keyUp.rawValue,
            callback: guardTimingCallback, userInfo: info
        )
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            guard let tap = port, let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
                ready.signal()
                return
            }
            let current = CFRunLoopGetCurrent()
            loop = current
            let clock = timingPort.flatMap { CFMachPortCreateRunLoopSource(nil, $0, 0) }
            if let clock { CFRunLoopAddSource(current, clock, .commonModes) }
            CFRunLoopAddSource(current, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
            CFRunLoopRemoveSource(current, source, .commonModes)
            if let clock { CFRunLoopRemoveSource(current, clock, .commonModes) }
            reset()
        }
        thread.name = "触控板防误触"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        guard loop != nil else { stop(); return nil }
    }

    @MainActor
    func stop() {
        rules.withLock {
            $0 = TrackpadGuardRules()
            endWait()
            cursor.finish()
        }
        if let port { CFMachPortInvalidate(port) }
        if let timingPort { CFMachPortInvalidate(timingPort) }
        if let loop { CFRunLoopStop(loop) }
    }

    @MainActor
    func configure(_ settings: TrackpadGuardSettings, devices: [TrackpadDevice]) -> Bool {
        guard let port, CFMachPortIsValid(port) else { return false }
        rules.withLock {
            if $0.configure(settings, devices: devices) {
                endWait()
                if !$0.hasProtectedInput { cursor.finish() }
            }
        }
        if let timingPort, CFMachPortIsValid(timingPort) {
            CGEvent.tapEnable(tap: timingPort, enable: !settings.alwaysProtect)
        }
        if !CGEvent.tapIsEnabled(tap: port) { CGEvent.tapEnable(tap: port, enable: true) }
        return CGEvent.tapIsEnabled(tap: port)
    }

    func reset() {
        rules.withLock {
            $0.reset()
            endWait()
            cursor.finish()
        }
    }

    private func report(_ outcome: TrackpadGuardRules.Outcome) {
        Task { @MainActor [onResult] in onResult(outcome) }
    }

    /// 只在新的一段保护开始时更新一次界面，不按触点帧数、按键数或拖动次数计数。
    private func update<T: Sendable>(_ edit: @Sendable (inout TrackpadGuardRules) -> T) -> T {
        let (result, added) = rules.withLock { state in
            let old = state.protectedCount
            let result = edit(&state)
            if state.protectedCount != old && state.hasProtectedInput {
                cursor.hold(at: CGEvent(source: nil)?.location)
                cursor.protect(typing: state.protectsWhileTyping)
            } else if cursor.holdPoint != nil && !state.hasProtectedInput {
                cursor.releasePoint()
            }
            if let pending = awaitingFrame, state.hasActiveContact(pending.id) { endWait() }
            return (result, state.protectedCount - old)
        }
        for _ in 0..<added { report(.protectedContact) }
        return result
    }

    func receive(_ id: UInt64, _ contacts: [ThreeFingerTapRecognizer.Contact]) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        return update { $0.frame(deviceID: id, contacts: contacts, now: now, sinceKey: Self.typingAge()) }
    }

    private func endWait() {
        awaitingFrame?.signal.signal()
        awaitingFrame = nil
    }

    private func waitForContact(sender: UInt64?, now: Double, sinceKey: Double) {
        let signal = rules.withLock { state -> DispatchSemaphore? in
            guard let id = state.needsFrame(sender: sender, now: now, sinceKey: sinceKey) else { return nil }
            let signal = DispatchSemaphore(value: 0)
            awaitingFrame = (id, signal)
            return signal
        }
        guard let signal else { return }
        _ = signal.wait(timeout: .now() + .milliseconds(12))
        rules.withLock { _ in
            if awaitingFrame?.signal === signal { awaitingFrame = nil }
        }
    }

    // 首帧还要考虑启用之前、热插拔期间以及按键监听临时不可用时的输入。
    private static func typingAge() -> Double {
        min(CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown),
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyUp),
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown),
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyUp))
    }

    fileprivate func noteKey(_ type: CGEventType) {
        if type == .keyDown || type == .keyUp {
            let now = ProcessInfo.processInfo.systemUptime
            update { $0.key(now: now) }
        } else if let timingPort, CFMachPortIsValid(timingPort), rules.withLock({ $0.protectsWhileTyping }) {
            CGEvent.tapEnable(tap: timingPort, enable: true)
        }
    }

    /// 窗口服务器可能在回调前已经移动了指针，单独丢弃事件不足以阻止可见位移。
    private func pointer(_ event: CGEvent, blocked: Bool) {
        if cursor.holdPoint != nil, let target = cursor.correction(for: event.location, blocked: blocked) {
            CGWarpMouseCursorPosition(target)
        }
        cursor.movement(blocked: blocked, hasDelta:
            event.getIntegerValueField(.mouseEventDeltaX) != 0 ||
            event.getIntegerValueField(.mouseEventDeltaY) != 0)
    }

    private func button(_ type: CGEventType) -> TrackpadGuardRules.Button {
        switch type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp: return .left
        case .rightMouseDown, .rightMouseDragged, .rightMouseUp: return .right
        default: return .other
        }
    }

    fileprivate func consume(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reset()
            if let port, CFMachPortIsValid(port) { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        let now = ProcessInfo.processInfo.systemUptime
        if type == .mouseMoved {
            // CGEvent 只在当前回调同步使用，绝不保存或跨线程传递。
            return rules.withLockUnchecked { state in
                let blocked = state.hasProtectedInput && event.getIntegerValueField(.eventSourceUnixProcessID) == 0
                    && state.blocksMotion(sender: ClickSource.id(of: event), now: now)
                pointer(event, blocked: blocked)
                return blocked
            }
        }
        if event.getIntegerValueField(.eventSourceUnixProcessID) != 0 {
            if type == .leftMouseDown || type == .rightMouseDown,
               rules.withLock({ $0.hasCorner(at: now) }) { report(.synthetic) }
            return false
        }
        let sender = ClickSource.id(of: event)
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let number = event.getIntegerValueField(.mouseEventNumber)
            let sinceKey = Self.typingAge()
            waitForContact(sender: sender, now: now, sinceKey: sinceKey)
            let decisionTime = ProcessInfo.processInfo.systemUptime
            let (blocked, outcome) = update { rules in
                let result = rules.down(number: number, sender: sender, now: decisionTime,
                                        sinceKey: sinceKey, button: button(type), receivedAt: now)
                if !result { cursor.reveal() }
                return (result, rules.outcome)
            }
            reportedDrag = false
            if let outcome { report(outcome) }
            return blocked
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let (blocked, late) = rules.withLockUnchecked { state in
                let blocked = state.drag(sender: sender, now: now, button: button(type))
                pointer(event, blocked: blocked)
                return (blocked, state.outcome == .continuation)
            }
            if blocked && late && !reportedDrag {
                reportedDrag = true
                report(.continuation)
            }
            return blocked
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            let number = event.getIntegerValueField(.mouseEventNumber)
            return rules.withLock { $0.up(number: number, button: button(type)) }
        case .scrollWheel:
            let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
            return rules.withLock {
                let blocked = continuous && $0.scroll(sender: sender, now: now, momentum: momentum)
                if !blocked && momentum == 0 { cursor.reveal() }
                return blocked
            }
        default:
            // 这里只会收到上面掩码中额外申请的触控手势，包含力度、捏合、旋转和轻扫。
            let (block, pressure) = rules.withLock {
                ($0.blocksGesture(sender: sender, now: now), $0.pressure(sender: sender))
            }
            if block { return true }
            guard pressure, type.rawValue == NSEvent.EventType.gesture.rawValue
                    || type.rawValue == NSEvent.EventType.pressure.rawValue else { return false }
            return autoreleasepool { NSEvent(cgEvent: event)?.type == .pressure }
        }
    }
}

private func guardTimingCallback(
    _: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ info: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let info { Unmanaged<TrackpadGuardTap>.fromOpaque(info).takeUnretainedValue().noteKey(type) }
    return Unmanaged.passUnretained(event)
}

private func guardClickCallback(
    _: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ info: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let info, Unmanaged<TrackpadGuardTap>.fromOpaque(info).takeUnretainedValue().consume(type, event) {
        return nil
    }
    return Unmanaged.passUnretained(event)
}
