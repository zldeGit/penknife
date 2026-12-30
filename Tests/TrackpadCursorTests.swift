import Foundation
import os

// swiftc -swift-version 6 Toolbox/Tools/InputDevices/TrackpadCursor.swift Tests/TrackpadCursorTests.swift -o build/TrackpadCursorTests && build/TrackpadCursorTests
// 用内存里的计数器测试。不会隐藏或移动真实指针。
@main
struct TrackpadCursorTests {
    struct State: Sendable {
        var visible = true
        var background: Bool? = false
        var hideOK = true
        var showOK = true
        var calls = [String]()
    }

    static func main() {
        let state = OSAllocatedUnfairLock(initialState: State())
        let driver = TrackpadCursor.Driver(
            visible: { state.withLock { $0.visible } },
            background: { state.withLock { $0.background } },
            setBackground: { value in
                state.withLock { $0.calls.append(value ? "on" : "off"); $0.background = value }
                return true
            },
            hide: { state.withLock { $0.calls.append("hide"); return $0.hideOK } },
            show: { state.withLock { $0.calls.append("show"); return $0.showOK } }
        )
        var cursor = TrackpadCursor(driver: driver)
        let first = CGPoint(x: -500, y: 820)
        let second = CGPoint(x: -495, y: 818)
        precondition(cursor.correction(for: second, blocked: true) == nil)
        cursor.hold(at: first)
        cursor.hold(at: second)
        precondition(cursor.correction(for: second, blocked: true) == first)
        precondition(cursor.correction(for: second, blocked: false) == nil)
        precondition(cursor.correction(for: first, blocked: true) == second)
        cursor.releasePoint()
        precondition(cursor.holdPoint == nil)
        cursor.hold(at: first)
        cursor.finish()
        precondition(cursor.holdPoint == nil)
        func calls() -> [String] { state.withLock { $0.calls } }
        cursor.protect(typing: false)
        precondition(calls().isEmpty)
        for _ in 0..<100 {
            cursor.protect(typing: true)
            cursor.movement(blocked: true, hasDelta: true)
        }
        cursor.movement(blocked: false, hasDelta: false)
        precondition(cursor.ownsHide && calls() == ["on", "hide"])
        cursor.movement(blocked: false, hasDelta: true)
        cursor.reveal()
        precondition(!cursor.ownsHide && calls() == ["on", "hide", "show", "off"])

        // 如果其他功能已经设置后台属性，恢复时不能关闭它。
        state.withLock { $0 = State(visible: false, background: true) }
        cursor.protect(typing: false)
        cursor.reveal()
        cursor.reveal()
        precondition(calls() == ["hide", "show"])
        state.withLock { $0 = State(background: nil) }
        cursor.protect(typing: true)
        cursor.reveal()
        precondition(calls().isEmpty)
        state.withLock { $0 = State(hideOK: false) }
        cursor.protect(typing: true)
        cursor.reveal()
        precondition(!cursor.ownsHide && calls() == ["on", "hide", "off"])
        state.withLock { $0 = State(showOK: false) }
        cursor.protect(typing: true)
        cursor.reveal()
        precondition(cursor.ownsHide)
        state.withLock { $0.showOK = true }
        cursor.movement(blocked: false, hasDelta: true)
        precondition(!cursor.ownsHide && calls() == ["on", "hide", "show", "show", "off"])
        state.withLock { $0 = State(showOK: false) }
        cursor.protect(typing: true)
        cursor.finish()
        precondition(calls() == ["on", "hide", "show", "show", "show"])
        state.withLock { $0.showOK = true }
        cursor.finish()
        cursor.finish()
        precondition(!cursor.ownsHide && calls().suffix(2) == ["show", "off"])
        print("TrackpadCursorTests passed")
    }
}
