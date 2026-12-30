import AppKit
import QuartzCore

/// 只旁听鼠标按下、拖动和松开。用同一个监听接收本应用、其他应用和菜单跟踪期间的事件。
@MainActor
final class MouseClickFeedback {
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var heldButtons = Set<Int64>()
    private var ring: ClickRing?
    var isSuspended = false {
        didSet { if isSuspended { reset() } }
    }

    func start() -> Bool {
        guard port == nil else { return true }
        let types: [CGEventType] = [
            .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .leftMouseUp, .rightMouseUp, .otherMouseUp
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, info in
                if let info {
                    let button = event.getIntegerValueField(.mouseEventButtonNumber)
                    let point = event.unflippedLocation
                    // 监听源挂在主线程的 commonModes，拖动窗口或打开菜单时也能收到松开事件。
                    nonisolated(unsafe) let pointer = info
                    MainActor.assumeIsolated {
                        Unmanaged<MouseClickFeedback>.fromOpaque(pointer).takeUnretainedValue()
                            .handle(type, button: button, at: point)
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return false }
        self.port = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
        port = nil
        source = nil
        reset()
    }

    private func reset() {
        heldButtons.removeAll()
        ring?.close()
        ring = nil
    }

    func handle(_ type: CGEventType, button: Int64, at point: CGPoint) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reset()
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return
        }
        guard !isSuspended else { return }
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            heldButtons.insert(button)
            if ring == nil { ring = ClickRing() }
            ring?.press(at: point)
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            if !heldButtons.isEmpty { ring?.move(to: point) }
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            guard heldButtons.remove(button) != nil, heldButtons.isEmpty else { return }
            ring?.release()
        default:
            break
        }
    }
}

/// 一个复用的小透明窗。收紧后保持图层的最终大小，只有松开才开始淡出。
@MainActor
private final class ClickRing {
    private let panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 32, height: 32))
    private let ring = CALayer()
    private var contractedAt = ContinuousClock.now
    private var fadeTask: Task<Void, Never>?

    init() {
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.level = .screenSaver
        panel.collectionBehavior.formUnion([.ignoresCycle, .transient])
        panel.isExcludedFromWindowsMenu = true

        let view = NSView(frame: NSRect(origin: .zero, size: panel.frame.size))
        view.wantsLayer = true
        ring.frame = view.bounds
        // 两侧各留一圈白边，深浅背景下都能辨认，中心透明不挡住点击目标。
        for (color, width) in [(NSColor.white, 4.0), (NSColor.systemBlue, 2.0)] {
            let stroke = CAShapeLayer()
            stroke.frame = ring.bounds
            stroke.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 5, dy: 5), transform: nil)
            stroke.fillColor = nil
            stroke.strokeColor = color.cgColor
            stroke.lineWidth = width
            ring.addSublayer(stroke)
        }
        ring.transform = CATransform3DMakeScale(0.73, 0.73, 1)
        view.layer?.addSublayer(ring)
        panel.contentView = view
    }

    func move(to point: CGPoint) {
        panel.setFrameOrigin(NSPoint(x: point.x - panel.frame.width / 2, y: point.y - panel.frame.height / 2))
    }

    func press(at point: CGPoint) {
        fadeTask?.cancel()
        move(to: point)
        contractedAt = .now + .milliseconds(95)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.removeAllAnimations()
        ring.opacity = 0.85
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let press = CABasicAnimation(keyPath: "transform.scale")
            press.fromValue = 1.06
            press.toValue = 0.73
            press.duration = 0.095
            press.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.55, 0.25, 1)
            ring.add(press, forKey: "press")
        }
        CATransaction.commit()
        panel.orderFrontRegardless()
    }

    func release() {
        // 快速点按也让收紧动画播完。连点时，下一次按下会取消上一次的淡出。
        fadeTask = Task { [weak self, contractedAt] in
            do {
                try await Task.sleep(until: contractedAt, clock: .continuous)
                try Task.checkCancellation()
                guard let self else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = self.ring.opacity
                fade.toValue = 0
                fade.duration = 0.15
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.ring.opacity = 0
                self.ring.add(fade, forKey: "fade")
                CATransaction.commit()
                try await Task.sleep(for: .milliseconds(150))
                try Task.checkCancellation()
                self.panel.orderOut(nil)
            } catch is CancellationError {
                return
            } catch {
                self?.panel.orderOut(nil)
            }
        }
    }

    func close() {
        fadeTask?.cancel()
        panel.close()
    }
}
