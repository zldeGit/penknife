import CoreGraphics
import Foundation
import os

/// 让鼠标滚轮反向，触控板不变。
///
/// 做法：在系统把滚动交给各个应用之前先经手一下，把方向取反。
/// 不开启时什么都不装；开启后也只在真的滚动时才干活。
/// 放在单独的线程上：它一旦变慢，全系统的滚动都会跟着卡，不能和界面挤在一起。
final class ScrollReverser: @unchecked Sendable {
    struct Options: Sendable, Equatable {
        /// 横向滚动也反向。
        var horizontal = true
        /// 由别的软件发出的滚动（例如 UU 远程）也反向。
        var fromSoftware = false
    }

    private let options = OSAllocatedUnfairLock(initialState: Options())
    // 下面两个只在 start / stop 里改，而这两个方法只从主线程调用；监听线程只读 port。
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?

    var isRunning: Bool { port != nil }

    func update(_ newOptions: Options) {
        options.withLock { $0 = newOptions }
    }

    /// 开始。没有辅助功能授权时系统不让装，返回 false。
    func start() -> Bool {
        guard port == nil else { return true }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(1) << CGEventType.scrollWheel.rawValue,
            callback: scrollCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.port = port

        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            guard let port = self.port else {
                ready.signal()
                return
            }
            runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(runLoop, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "滚轮反向"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    func stop() {
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        if let runLoop { CFRunLoopStop(runLoop) }
        self.port = nil
        runLoop = nil
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // 系统觉得我们反应慢时会停掉监听，重新打开即可。
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return
        }
        guard type == .scrollWheel else { return }
        let options = options.withLock { $0 }
        if Self.shouldReverse(event, options: options) {
            Self.reverse(event, horizontal: options.horizontal)
        }
    }

    /// 触控板的滚动是连续的，普通滚轮是一格一格的，靠这一点区分。
    static func shouldReverse(_ event: CGEvent, options: Options) -> Bool {
        if event.getIntegerValueField(.eventSourceUnixProcessID) != 0 {
            return options.fromSoftware
        }
        return event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0
    }

    static func reverse(_ event: CGEvent, horizontal: Bool) {
        flip(event, .scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1)
        if horizontal {
            flip(event, .scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2)
        }
    }

    /// 同一次滚动用三种精度各记了一遍，要一起取反。
    /// 先全部读出来再写：写"格数"时系统会顺手重算另外两个，所以格数必须最先写。
    private static func flip(_ event: CGEvent, _ line: CGEventField, _ point: CGEventField, _ fixed: CGEventField) {
        let lineValue = event.getIntegerValueField(line)
        let pointValue = event.getDoubleValueField(point)
        let fixedValue = event.getDoubleValueField(fixed)
        event.setIntegerValueField(line, value: -lineValue)
        event.setDoubleValueField(point, value: -pointValue)
        event.setDoubleValueField(fixed, value: -fixedValue)
    }
}

private func scrollCallback(
    _: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ info: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let info {
        Unmanaged<ScrollReverser>.fromOpaque(info).takeUnretainedValue().handle(type, event)
    }
    return Unmanaged.passUnretained(event)
}
