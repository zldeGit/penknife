import CoreGraphics
import Darwin
import Foundation

/// Penknife 没有前台窗口时，系统通常不允许它改变指针可见性。
/// 只在配对隐藏期间临时启用本进程连接的属性，不能改变别的应用的隐藏计数。
private enum BackgroundCursor {
    typealias Connection = @convention(c) () -> Int32
    typealias Read = @convention(c) (Int32, Int32, CFString, UnsafeMutablePointer<Unmanaged<CFTypeRef>?>) -> Int32
    typealias Write = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    typealias Visible = @convention(c) () -> UInt32

    static let connection = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSMainConnectionID")
        .map { unsafeBitCast($0, to: Connection.self) }
    static let read = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSCopyConnectionProperty")
        .map { unsafeBitCast($0, to: Read.self) }
    static let write = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSSetConnectionProperty")
        .map { unsafeBitCast($0, to: Write.self) }
    static let visible = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGCursorIsVisible")
        .map { unsafeBitCast($0, to: Visible.self) }

    static func enabled(_ id: Int32) -> Bool? {
        var result: Unmanaged<CFTypeRef>?
        guard read?(id, id, "SetsCursorInBackground" as CFString, &result) == 0 else { return nil }
        return (result?.takeRetainedValue() as? Bool) ?? false
    }

    static func set(_ id: Int32, _ enabled: Bool) -> Bool {
        write?(id, id, "SetsCursorInBackground" as CFString,
               enabled ? kCFBooleanTrue : kCFBooleanFalse) == 0
    }
}

/// 由触点和事件回调共用，在 TrackpadGuardTap 的规则锁中调用，避免延迟隐藏盖过正常移动。
struct TrackpadCursor: Sendable {
    struct Driver: Sendable {
        let visible: @Sendable () -> Bool?
        let background: @Sendable () -> Bool?
        let setBackground: @Sendable (Bool) -> Bool
        let hide: @Sendable () -> Bool
        let show: @Sendable () -> Bool

        static func system() -> Driver {
            let id = BackgroundCursor.connection?() ?? 0
            return Driver(
                visible: { BackgroundCursor.visible.map { $0() != 0 } },
                background: { id == 0 ? nil : BackgroundCursor.enabled(id) },
                setBackground: { id != 0 && BackgroundCursor.set(id, $0) },
                hide: { CGDisplayHideCursor(0) == .success },
                show: { CGDisplayShowCursor(0) == .success }
            )
        }
    }

    private let driver: Driver
    private(set) var ownsHide = false
    // 只为当前这一段接触保留一个临时点。松手、断开、关闭或重置后立即丢弃。
    private(set) var holdPoint: CGPoint?
    private var restoreBackground = false

    init(driver: Driver = .system()) { self.driver = driver }

    mutating func hold(at point: @autoclosure () -> CGPoint?) {
        guard holdPoint == nil else { return }
        holdPoint = point()
    }

    mutating func releasePoint() { holdPoint = nil }

    mutating func correction(for position: CGPoint, blocked: Bool) -> CGPoint? {
        guard let holdPoint, holdPoint != position else { return nil }
        if blocked { return holdPoint }
        // 另一台鼠标或触控板在操作时立即让出，避免把它拉回原处。
        self.holdPoint = position
        return nil
    }

    mutating func protect(typing: Bool) {
        guard !ownsHide else { return }
        // 打字时第一帧位移可能已经令指针重现。非打字的常开模式只维持原本的隐藏状态。
        guard typing || driver.visible() == false else { return }
        guard let enabled = driver.background() else { return }
        if !enabled {
            guard driver.setBackground(true) else { return }
            restoreBackground = true
        }
        ownsHide = driver.hide()
        if !ownsHide { reveal() }
    }

    /// 抬手和零位移通知不改变可见性，第一次正常移动才交还显示控制。
    mutating func movement(blocked: Bool, hasDelta: @autoclosure () -> Bool) {
        if !blocked && (ownsHide || restoreBackground) && hasDelta() { reveal() }
    }

    mutating func reveal() {
        if ownsHide {
            guard driver.show() else { return }
            ownsHide = false
        }
        if restoreBackground && driver.setBackground(false) { restoreBackground = false }
    }

    /// 停掉监听后不会再有正常移动帮助恢复，短暂失败时在交出控制前重试。
    mutating func finish() {
        releasePoint()
        for _ in 0..<3 {
            guard ownsHide || restoreBackground else { return }
            reveal()
        }
    }
}
