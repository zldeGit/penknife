import Carbon.HIToolbox
import CoreGraphics
import IOKit.hidsystem

// swiftc -swift-version 6 Toolbox/Core/HotKey/*.swift Toolbox/Core/{Log,FloatingPanel}.swift Tests/SideHotKeyTests.swift -o build/SideHotKeyTests && build/SideHotKeyTests
// 只向进程内的过滤器输入事件，不向系统发按键，也不依赖当前用户的授权和快捷键。
@main
struct SideHotKeyTests {
    static func main() {
        checkRouting(.command, cmdKey, .maskCommand, NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK)
        checkRouting(.control, controlKey, .maskControl, NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK)
        checkRouting(.option, optionKey, .maskAlternate, NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK)
        checkRouting(.shift, shiftKey, .maskShift, NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK)
        checkGesture()
        print("SideHotKeyTests passed")
    }

    static func checkRouting(
        _ modifier: ShortcutModifier, _ carbon: Int, _ common: CGEventFlags, _ leftBit: Int32, _ rightBit: Int32
    ) {
        let key = UInt32(kVK_F18)
        let any = KeyCombo(keyCode: key, modifiers: UInt32(carbon))
        let left = any.withSide(.left, for: modifier)
        let right = any.withSide(.right, for: modifier)
        let l = CGEventFlags(rawValue: common.rawValue | UInt64(leftBit))
        let r = CGEventFlags(rawValue: common.rawValue | UInt64(rightBit))
        var filter = SideHotKeyFilter()
        func send(_ type: CGEventType, _ flags: CGEventFlags, repeatKey: Bool = false) -> SideHotKeyFilter.Result {
            filter.handle(type: type, key: key, flags: flags, isRepeat: repeatKey)
        }

        filter.update([1: left, 2: right])
        precondition(send(.keyDown, l) == .trigger(1))
        precondition(send(.keyDown, r, repeatKey: true) == .consume)
        precondition(send(.keyUp, []) == .consume)
        precondition(send(.keyDown, r) == .trigger(2))
        precondition(send(.keyUp, r) == .consume)
        precondition(send(.keyDown, common) == .pass)
        precondition(send(.keyDown, l.union(r)) == .pass)
        precondition(filter.handle(type: .keyDown, key: key + 1, flags: r, isRepeat: false) == .pass)

        // 移除左侧后，整组左侧事件都要交给原应用，长按中途换到右侧也不接管。
        filter.update([2: right])
        precondition(send(.keyDown, l) == .pass)
        precondition(send(.keyDown, r, repeatKey: true) == .pass)
        precondition(send(.keyUp, r) == .pass)
        precondition(send(.keyDown, r) == .trigger(2))
        filter.update([:])
        precondition(send(.keyUp, []) == .consume)
        precondition(send(.keyDown, r) == .pass)
        filter.update([3: any])
        precondition(send(.keyDown, l) == .pass)
    }

    static func checkGesture() {
        let flags = ShortcutModifier.gestureFlags([.maskCommand, .maskControl]) {
            Int($0) == kVK_RightCommand || Int($0) == kVK_Control
        }
        let expected = KeyCombo.threeFingerTap(modifiers: UInt32(cmdKey | controlKey))
            .withSide(.right, for: .command).withSide(.left, for: .control)
        precondition(expected.matchesModifiers(flags))
        precondition(ShortcutModifier.gestureFlags(flags) { _ in fatalError("已有左右位置") } == flags)

        var recognizer = ThreeFingerTapRecognizer()
        let contacts = (1...3).map {
            ThreeFingerTapRecognizer.Contact(identifier: Int32($0), state: 3, x: 0.5, y: 0.5)
        }
        let start = recognizer.processFrame(
            contacts: contacts, timestamp: 1, physicalButtonDown: false, currentModifiers: flags
        )
        let end = recognizer.processFrame(
            contacts: [], timestamp: 1.1, physicalButtonDown: false, currentModifiers: []
        )
        precondition(start == nil && end == flags)
    }
}
