import AppKit
import Carbon.HIToolbox

/// 框选界面：屏幕蒙上一层淡淡的灰，用户有两种选法：
/// - 鼠标指着的区域会被自动框出来，点一下就选中它。
///   框的是窗口里鼠标所指的那一部分（图片、按钮、侧边栏……）；滚动滚轮可以把框放大到上一层，直到整个窗口、整块屏幕。
///   鼠标在桌面上时框出的是整块屏幕。
/// - 按住拖动，自己框出任意一块区域。
///
/// 框选时鼠标旁边还会显示所指位置的颜色值，按 C 复制它并退出。
///
/// 自己做这一步（而不是交给系统截图程序），是为了确切知道用户框的是屏幕上哪一块，
/// 截完后图才能原地不动地留在那里。
@MainActor
final class SelectionOverlay {
    private var panels: [(panel: FloatingPanel, view: SelectionView)] = []
    private var selectionKeys: HotKeyCenter.Registration?
    private var completion: ((Screenshot?) -> Void)?

    /// 在定格画面上框选。完成后交回裁好的图，取消时交回 nil。
    func begin(screens: [FrozenScreen], layout: SelectionLayout, completion: @escaping (Screenshot?) -> Void) {
        guard panels.isEmpty, !screens.isEmpty else {
            completion(nil)
            return
        }
        self.completion = completion

        let mouse = NSEvent.mouseLocation
        // 普通窗口里的弹层也会在失焦时收起，不能靠窗口层级判断是否需要保留焦点。
        selectionKeys = HotKeyCenter.shared.registerSelectionKeys(
            cancel: { [weak self] in self?.finish(nil) },
            copyColor: { [weak self] in
                let mouse = NSEvent.mouseLocation
                self?.panels.first { $0.panel.frame.contains(mouse) }?.view.copyHoveredColor()
            }
        )
        // 每块显示器各盖一层。
        for screen in screens {
            let panel = FloatingPanel(contentRect: screen.frame)
            panel.acceptsKeyFocus = selectionKeys == nil
            panel.acceptsMouseMovedEvents = true
            panel.hasShadow = false
            panel.animationBehavior = .none
            panel.isOpaque = true
            panel.backgroundColor = .black
            // 盖在所有东西上面，包括菜单栏和程序坞。
            panel.level = .screenSaver

            let view = SelectionView(screen: screen, layout: layout)
            view.onFinish = { [weak self, weak screen] rect in
                self?.finish(rect, from: screen)
            }
            panel.contentView = view
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            panels.append((panel, view))
            if screen.frame.contains(mouse) {
                if panel.canBecomeKey {
                    panel.makeKey()
                    panel.makeFirstResponder(view)
                }
                view.setMouse(NSPoint(x: mouse.x - screen.frame.minX, y: mouse.y - screen.frame.minY))
            }
        }
    }

    private func finish(_ rect: NSRect?, from source: FrozenScreen? = nil) {
        guard let callback = completion else { return }
        completion = nil
        if let selectionKeys {
            HotKeyCenter.shared.unregister(selectionKeys)
            self.selectionKeys = nil
        }
        for (panel, view) in panels {
            panel.close()
            view.releaseFrame()
            panel.contentView = nil
        }
        panels.removeAll()

        // 只留选中屏幕的原图，先释放其他屏幕和边界缓存，再为选区分配像素。
        let screenshot = rect.flatMap { source?.screenshot(in: $0) }
        callback(screenshot)
        if rect != nil, screenshot == nil { Toast.show("裁剪截图失败", seconds: 2.5) }
    }
}

/// 每次截图独立保存窗口的遮挡顺序和选区。鼠标移走、原弹层关闭后这些边界仍然有效。
@MainActor
final class SelectionLayout {
    private let mouse: NSPoint
    private let windows: [DetectedWindow]
    private var elements: [NSRect] = []
    private let initialWindow: Int?

    init(windows: [DetectedWindow], mouse: NSPoint) {
        self.windows = windows
        self.mouse = mouse
        initialWindow = windows.firstIndex { $0.rect.contains(mouse) }
    }

    static func capture() -> SelectionLayout {
        let mouse = NSEvent.mouseLocation
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let windows = list.compactMap {
            DetectedWindow(info: $0, primaryHeight: primaryHeight, ownPID: ownPID, frontPID: frontPID)
        }
        return SelectionLayout(windows: windows, mouse: mouse)
    }

    func captureElements(using snapshot: @MainActor (NSPoint, pid_t, NSRect) -> [NSRect] = ElementDetector.snapshot) {
        guard let initialWindow else { return }
        let window = windows[initialWindow]
        guard !window.isFloating else { return }
        elements = snapshot(mouse, window.pid, window.rect)
    }

    /// 从最细到最粗，按实际屏幕范围裁掉跨屏部分。保存的选区优先于已经变化的页面。
    func candidates(at point: NSPoint, on screen: FrozenScreen) -> [NSRect] {
        let origin = screen.frame.origin
        let bounds = NSRect(origin: .zero, size: screen.frame.size)
        let index = windows.firstIndex { $0.rect.contains(point) }
        let window = index.map { windows[$0] }
        var found = index == initialWindow ? elements.filter { $0.contains(point) } : []
        if window?.isFloating != true {
            if let visual = screen.rectangle(at: point),
               !found.contains(where: { ElementDetector.isNearlyEqual($0, visual) }) {
                found.append(visual)
                found.sort { $0.width * $0.height < $1.width * $1.height }
            }
            // 没有快照时沿用普通控件检测。只记到大容器时，必须仍能对上同一容器才补充子项，
            // 防止弹层消失后，蓝框跳到它背后的控件。
            if let window {
                if let outer = found.first {
                    if outer.width * outer.height > window.rect.width * window.rect.height * 0.3 {
                        let live = ElementDetector.frames(at: point, pid: window.pid, within: window.rect)
                        if let match = live.firstIndex(where: { ElementDetector.isNearlyEqual($0, outer) }) {
                            found.insert(contentsOf: live[..<match], at: 0)
                        }
                    }
                } else {
                    found = ElementDetector.frames(at: point, pid: window.pid, within: window.rect)
                }
            }
        }
        if let window { found.append(window.rect) }
        var result: [NSRect] = []
        for frame in found {
            let local = frame.offsetBy(dx: -origin.x, dy: -origin.y).intersection(bounds)
            guard local.width >= 16, local.height >= 16 else { continue }
            if let last = result.last, ElementDetector.isNearlyEqual(last, local) {
                result[result.count - 1] = local
                continue
            }
            result.append(local)
        }
        if result.last != bounds { result.append(bounds) }
        return result
    }
}

/// 屏幕上的一个窗口。
struct DetectedWindow {
    /// 位置，屏幕坐标（原点在主屏幕左下角）。
    let rect: NSRect
    /// 属于哪个程序。检测窗口里面的区域时要向这个程序询问。
    let pid: pid_t
    let isFloating: Bool

    init?(info: [String: Any], primaryHeight: CGFloat, ownPID: pid_t, frontPID: pid_t?) {
        guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
              let layer = info[kCGWindowLayer as String] as? Int,
              (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
              let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dictionary),
              bounds.width >= 16, bounds.height >= 16
        else { return nil }

        // 下拉终端和菜单可以不激活所属应用。前台应用的弹出层也不一定恰好在这两层。
        let panel = layer == NSWindow.Level.floating.rawValue || layer == NSWindow.Level.popUpMenu.rawValue
        let frontOverlay = pid == frontPID && layer > 0 && layer < NSWindow.Level.screenSaver.rawValue
        isFloating = panel || frontOverlay
        guard layer == 0 || isFloating else { return nil }
        self.pid = pid
        // 系统给的坐标原点在主屏幕左上角，换成界面框架用的左下角。
        rect = NSRect(x: bounds.minX, y: primaryHeight - bounds.maxY, width: bounds.width, height: bounds.height)
    }
}

/// 一块屏幕上的框选层：画灰色蒙层、检测到的窗口边框、选框、尺寸数字，并处理鼠标和按键。
private final class SelectionView: NSView {
    /// 给出选中的区域（这块屏幕内的坐标）；取消时给 nil。
    var onFinish: (NSRect?) -> Void = { _ in }

    private var screen: FrozenScreen?
    private let layout: SelectionLayout
    private let artwork: SelectionLayers

    init(screen: FrozenScreen, layout: SelectionLayout) {
        self.screen = screen
        self.layout = layout
        artwork = SelectionLayers(screen: screen)
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size))
        // 由视图托管现成的图层树，AppKit 不再为选框绘制全屏位图。
        layer = artwork.root
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    /// AppKit 在鼠标事件结束前仍可能持有窗口。显示贴图前主动放掉各屏的原图和边界缓存。
    func releaseFrame() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(detect), object: nil)
        artwork.clearImage()
        screen?.discardEdgeCache()
        screen = nil
    }

    private var dragStart: NSPoint?
    private var dragCurrent: NSPoint?
    private var mouse: NSPoint?

    /// 鼠标所指位置上可以选的各层区域（本层坐标），从最细到最粗：
    /// 窗口里的各层区域 → 整个窗口 → 整块屏幕。
    private var candidates: [NSRect] = []
    /// 用户用滚轮往上走了几层。0 是最细的那一层。
    private var level = 0
    private var scrollAccumulated: CGFloat = 0
    private var lastDetection: TimeInterval = 0

    /// 只把指针下的一个像素换成 sRGB，不再为取色缩放、缓存一整张屏幕。
    private let colorContext = CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )

    /// 鼠标所指位置的颜色，写成 #RRGGBB。
    private var hoveredColor: (hex: String, color: NSColor)? {
        guard let mouse, let screen, let colorContext, let data = colorContext.data else { return nil }
        let image = screen.image
        let x = min(max(Int(mouse.x * CGFloat(image.width) / bounds.width), 0), image.width - 1)
        let y = min(max(Int(mouse.y * CGFloat(image.height) / bounds.height), 0), image.height - 1)
        let pixelRect = CGRect(x: x, y: image.height - 1 - y, width: 1, height: 1)
        guard let sample = image.cropping(to: pixelRect) else { return nil }
        colorContext.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = data.assumingMemoryBound(to: UInt8.self)
        let red = pixel[0], green = pixel[1], blue = pixel[2]
        return (
            String(format: "#%02X%02X%02X", red, green, blue),
            NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
        )
    }

    /// 按下后鼠标移动超过这么多个点，才算"拖动"；不到就算"点了一下"。
    private static let dragThreshold: CGFloat = 4
    /// 两次检测之间至少隔这么久（秒）。检测要向别的应用询问，鼠标每动一下都问会拖慢界面。
    private static let detectionInterval: TimeInterval = 0.03

    func setMouse(_ point: NSPoint) {
        mouse = point
        detect()
    }

    /// 鼠标现在指着的那个框。
    private var hovered: NSRect? {
        guard mouse != nil, !candidates.isEmpty else { return nil }
        return candidates[min(level, candidates.count - 1)]
    }

    /// 重新检测鼠标所指位置上的各层区域。
    @objc private func detect() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(detect), object: nil)
        lastDetection = ProcessInfo.processInfo.systemUptime
        guard let mouse, let screen else {
            candidates = []
            updateArtwork()
            return
        }

        let screenPoint = NSPoint(x: mouse.x + screen.frame.minX, y: mouse.y + screen.frame.minY)
        let result = layout.candidates(at: screenPoint, on: screen)

        // 鼠标指到了别的东西上：滚轮调过的层数作废，回到最细的一层。
        if result.first != candidates.first {
            level = 0
        }
        candidates = result
        level = min(level, candidates.count - 1)
        updateArtwork()
    }

    /// 鼠标移动时调用：离上次检测够久就马上检测，否则约好稍后补一次，保证鼠标停下后框是准的。
    private func scheduleDetection() {
        let elapsed = ProcessInfo.processInfo.systemUptime - lastDetection
        if elapsed >= Self.detectionInterval {
            detect()
        } else {
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(detect), object: nil)
            perform(#selector(detect), with: nil, afterDelay: Self.detectionInterval - elapsed)
            // 十字线和取色无需等待下一次边界检测。
            updateArtwork()
        }
    }

    /// 用户是不是正在拖动自选（而不只是按下还没动）。
    private var isDragging: Bool {
        guard let dragStart, let dragCurrent else { return false }
        return abs(dragStart.x - dragCurrent.x) > Self.dragThreshold
            || abs(dragStart.y - dragCurrent.y) > Self.dragThreshold
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self
        ))
    }

    private var selection: NSRect? {
        guard let dragStart, let dragCurrent else { return nil }
        return NSRect(
            x: min(dragStart.x, dragCurrent.x),
            y: min(dragStart.y, dragCurrent.y),
            width: abs(dragStart.x - dragCurrent.x),
            height: abs(dragStart.y - dragCurrent.y)
        ).integral
    }

    private func updateArtwork() {
        let dragging = isDragging
        artwork.update(rect: dragging ? selection : hovered, dragging: dragging, mouse: mouse, color: hoveredColor)
    }

    // MARK: 鼠标和按键

    private func location(of event: NSEvent) -> NSPoint {
        let point = convert(event.locationInWindow, from: nil)
        return NSPoint(
            x: min(max(point.x, bounds.minX), bounds.maxX),
            y: min(max(point.y, bounds.minY), bounds.maxY)
        )
    }

    override func mouseMoved(with event: NSEvent) {
        // 有两块屏幕时，每块屏幕各有一层。鼠标移到哪一层，就让哪一层接收按键，
        // 这样按 C 取色、按 Esc 取消，针对的都是鼠标所在的这块屏幕。
        if let window, window.canBecomeKey, !window.isKeyWindow {
            window.makeKey()
            window.makeFirstResponder(self)
        }
        mouse = location(of: event)
        NSCursor.crosshair.set()
        scheduleDetection()
    }

    override func mouseExited(with event: NSEvent) {
        mouse = nil
        detect()
    }

    /// 滚轮：往上滚把框放大到上一层，往下滚缩回更细的一层。
    override func scrollWheel(with event: NSEvent) {
        guard !isDragging, candidates.count > 1 else { return }
        // 触控板一次滑动会发来很多小数值，攒够一定量才算一格；鼠标滚轮一格就算一格。
        let step: CGFloat = event.hasPreciseScrollingDeltas ? 24 : 1
        scrollAccumulated += event.scrollingDeltaY
        guard abs(scrollAccumulated) >= step else { return }
        let direction = scrollAccumulated > 0 ? 1 : -1
        scrollAccumulated = 0
        level = min(max(level + direction, 0), candidates.count - 1)
        updateArtwork()
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = location(of: event)
        dragCurrent = dragStart
        // 快速移动后立刻点按也要用落点的边界，不能沿用上一帧的蓝框。
        if let dragStart { setMouse(dragStart) }
    }

    override func mouseDragged(with event: NSEvent) {
        dragCurrent = location(of: event)
        mouse = dragCurrent
        updateArtwork()
    }

    override func mouseUp(with event: NSEvent) {
        let dragged = isDragging
        let manual = selection
        dragStart = nil
        dragCurrent = nil

        if dragged {
            // 拖动自选：用拖出来的框。
            if let manual, manual.width >= 3, manual.height >= 3 {
                onFinish(manual)
            } else {
                updateArtwork()
            }
        } else if let hovered {
            // 只是点了一下：选中蓝框框着的那一块。
            onFinish(hovered.integral)
        } else {
            updateArtwork()
        }
    }

    /// 右键取消。
    override func rightMouseDown(with event: NSEvent) {
        onFinish(nil)
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape:
            onFinish(nil)
        case kVK_ANSI_C:
            copyHoveredColor()
        default:
            break
        }
    }

    func copyHoveredColor() {
        guard !isDragging, let hovered = hoveredColor else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(hovered.hex, forType: .string)
        onFinish(nil)
        Toast.show("已复制颜色 \(hovered.hex)")
    }
}
