import CoreGraphics
import Foundation
import os

/// 仅处理指定了左右位置的键盘快捷键，和鼠标中键、侧键。未命中的按键（含另一侧）原样交给前台应用。
struct SideHotKeyFilter: Sendable {
    enum Result: Equatable {
        case pass, consume, trigger(UInt32)
    }

    private var routes: [UInt32: [(id: UInt32, combo: KeyCombo)]] = [:]
    private var consumed: Set<UInt32> = []

    mutating func update(_ bindings: [UInt32: KeyCombo]) {
        routes.removeAll(keepingCapacity: true)
        for (id, combo) in bindings where combo.needsEventTap {
            routes[combo.keyCode, default: []].append((id, combo))
        }
    }

    mutating func handle(
        type: CGEventType, key: UInt32, flags: CGEventFlags, isRepeat: Bool
    ) -> Result {
        // 松开修饰键后，重复事件和抬键仍跟随最初那次按下；不重复执行动作。
        if type == .keyUp || type == .otherMouseUp {
            return consumed.remove(key) == nil ? .pass : .consume
        }
        // 按住鼠标键移动时，前台应用没收到按下，也不该收到拖动。
        if type == .otherMouseDragged { return consumed.contains(key) ? .consume : .pass }
        guard type == .keyDown || type == .otherMouseDown else { return .pass }
        if isRepeat { return consumed.contains(key) ? .consume : .pass }
        consumed.remove(key)
        guard let route = routes[key]?.first(where: { $0.combo.matchesModifiers(flags) }) else {
            return .pass
        }
        consumed.insert(key)
        return .trigger(route.id)
    }
}

/// 独立线程只匹配快捷键，绝不等待主线程的截图、窗口操作等任务。
/// port 在启动线程前设定，loop 在 ready 信号前设定，之后二者都不再改写。
final class SideHotKeyTap: @unchecked Sendable {
    private let filter = OSAllocatedUnfairLock(initialState: SideHotKeyFilter())
    private var port: CFMachPort?
    private var loop: CFRunLoop?

    @MainActor
    init?() {
        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
            | CGEventMask(1) << CGEventType.keyUp.rawValue
            | CGEventMask(1) << CGEventType.otherMouseDown.rawValue
            | CGEventMask(1) << CGEventType.otherMouseDragged.rawValue
            | CGEventMask(1) << CGEventType.otherMouseUp.rawValue
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: sideHotKeyCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return nil }
        self.port = port
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            guard let tap = self.port, let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
                ready.signal()
                return
            }
            loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
            CFRunLoopRemoveSource(loop, source, .commonModes)
        }
        thread.name = "左右修饰键和鼠标按键"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        guard loop != nil else {
            CFMachPortInvalidate(port)
            return nil
        }
    }

    func update(_ bindings: [UInt32: KeyCombo]) {
        filter.withLock { $0.update(bindings) }
    }

    func ensureEnabled() -> Bool {
        guard let port, CFMachPortIsValid(port) else { return false }
        if !CGEvent.tapIsEnabled(tap: port) { CGEvent.tapEnable(tap: port, enable: true) }
        return CGEvent.tapIsEnabled(tap: port)
    }

    func stop() {
        update([:])
        if let port { CFMachPortInvalidate(port) }
        if let loop { CFRunLoopStop(loop) }
    }

    fileprivate func consume(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port, CFMachPortIsValid(port) { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        let key: UInt32
        var flags = event.flags
        var repeated = false
        switch type {
        case .otherMouseDown, .otherMouseDragged, .otherMouseUp:
            let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            guard let combo = KeyCombo.mouse(button: button) else { return false }
            key = combo.keyCode
            // 鼠标事件里不一定写明修饰键是左边还是右边的，缺的时候补读键位。
            if type == .otherMouseDown {
                flags = ShortcutModifier.gestureFlags(flags) {
                    CGEventSource.keyState(.combinedSessionState, key: $0)
                }
            }
        default:
            key = UInt32(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        }
        let result = filter.withLock { [flags, repeated] in
            $0.handle(type: type, key: key, flags: flags, isRepeat: repeated)
        }
        switch result {
        case .pass: return false
        case .consume: return true
        case .trigger(let id):
            Task { @MainActor in HotKeyCenter.shared.fire(id: id) }
            return true
        }
    }
}

private func sideHotKeyCallback(
    _: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ info: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let info, Unmanaged<SideHotKeyTap>.fromOpaque(info).takeUnretainedValue().consume(type, event) {
        return nil
    }
    return Unmanaged.passUnretained(event)
}
