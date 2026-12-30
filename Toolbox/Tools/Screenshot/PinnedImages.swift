import AppKit
import Carbon.HIToolbox

/// 贴在屏幕上的图。每张图是一个浮在所有应用上面的小窗口：
/// - 拖动可以移动，滚轮缩放，按住 ⌥ 滚轮调透明度；
/// - 可以在上面画箭头、打码；
/// - 双击或按 Esc 关闭，右键有复制、保存等操作。
@MainActor
final class PinnedImages: NSObject, NSWindowDelegate {
    private var panels: [FloatingPanel] = []

    /// 把图贴在它原来的位置。返回这张贴图的窗口，调用方可以用它把贴图关掉。
    /// - Parameters:
    ///   - onCopy: 用户在右键菜单里选了"复制"。参数是带着标注的图。
    ///   - onSave: 用户在右键菜单里选了"保存"。参数是带着标注的图。
    @discardableResult
    func pin(
        _ screenshot: Screenshot,
        onCopy: @escaping (Screenshot) -> Void,
        onSave: @escaping (Screenshot) -> Void
    ) -> NSWindow {
        let frame = screenshot.screenRect
        let panel = FloatingPanel(contentRect: frame)
        // 贴图是不透明的图片，让系统给它画阴影，和下面的内容区分开。
        panel.isOpaque = true
        panel.backgroundColor = .windowBackgroundColor

        let view = PinnedImageView(frame: NSRect(origin: .zero, size: frame.size))
        view.screenshot = screenshot
        view.onCopy = onCopy
        view.onSave = onSave
        view.onCloseAll = { [weak self] in self?.closeAll() }
        panel.contentView = view
        panel.delegate = self
        panel.orderFrontRegardless()
        panels.append(panel)
        return panel
    }

    private func view(of window: NSWindow) -> PinnedImageView? {
        window.contentView as? PinnedImageView
    }

    /// 让某张贴图先把按键交给 handler 处理（参数是按键编号，返回 true 表示已处理）。传 nil 取消。
    /// 图刚截完、还在等用户选怎么处理时用：这时点过图片后，按钮条上那些键仍然要管用。
    func setKeyHandler(_ handler: ((UInt16) -> Bool)?, for window: NSWindow) {
        view(of: window)?.onKeyDown = handler
    }

    /// 标记这张图是不是"刚截完、还没选怎么处理"。这个阶段不让缩放，免得旁边的按钮条对不上位置。
    func setPending(_ pending: Bool, for window: NSWindow) {
        view(of: window)?.isPending = pending
    }

    /// 这张贴图的标注状态（正在用哪个工具、画了几处）。
    func annotationState(for window: NSWindow) -> AnnotationState? {
        view(of: window)?.state
    }

    func undoAnnotation(for window: NSWindow) {
        view(of: window)?.undo()
    }

    /// 这张贴图现在的样子：有标注就是把标注画进去之后的图，没有就是原图。
    func rendered(for window: NSWindow) -> Screenshot? {
        view(of: window)?.rendered()
    }

    func closeAll() {
        for panel in panels {
            panel.close()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? FloatingPanel else { return }
        panels.removeAll { $0 === closing }
    }
}

/// 贴图窗口里的内容：画出图片和标注，并处理拖动、缩放、双击、右键和按键。
private final class PinnedImageView: NSView {
    var screenshot: Screenshot?
    var onCopy: (Screenshot) -> Void = { _ in }
    var onSave: (Screenshot) -> Void = { _ in }
    var onCloseAll: () -> Void = {}
    var onKeyDown: ((UInt16) -> Bool)?
    var isPending = false

    let state = AnnotationState()
    private var annotations: [Annotation] = []
    /// 正在拖动、还没松手的那一处标注。
    private var draft: Annotation?
    private var dragOrigin: CGPoint?
    /// 正在被拖着挪位置的那一处标注是第几个；没有在挪时为 nil。
    private var movingIndex: Int?
    private var moveLast: CGPoint?

    override var acceptsFirstResponder: Bool { true }

    /// 窗口不在最前面时，第一下点击也直接生效（否则要先点一下激活，再点一下才能拖）。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 图片原本的显示大小。贴图被缩放后，窗口变了，这个不变；标注的坐标按它来记。
    private var imageSize: CGSize {
        screenshot?.screenRect.size ?? bounds.size
    }

    /// 现在的显示大小是原本的几倍。
    private var zoom: CGFloat {
        imageSize.width > 0 ? bounds.width / imageSize.width : 1
    }

    // MARK: 画

    override func draw(_ dirtyRect: NSRect) {
        guard let screenshot, let context = NSGraphicsContext.current?.cgContext else { return }

        context.saveGState()
        // 之后都按"图片坐标"来画，缩放交给这一句。
        context.scaleBy(x: zoom, y: zoom)
        screenshot.image.draw(in: NSRect(origin: .zero, size: imageSize))
        var all = annotations
        if let draft {
            all.append(draft)
        }
        AnnotationRenderer.draw(all, in: context, base: screenshot.cgImage, imageSize: imageSize)
        context.restoreGState()

        // 描一圈细边，贴在颜色相近的内容上时也能看出边界。
        NSColor.separatorColor.setStroke()
        let border = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        border.stroke()
    }

    /// 带着标注的图。没有标注时就是原图，不多做一遍处理。
    func rendered() -> Screenshot? {
        guard let screenshot else { return nil }
        guard !annotations.isEmpty,
              let flattened = AnnotationRenderer.flatten(
                  base: screenshot.cgImage, imageSize: imageSize, annotations: annotations
              )
        else { return screenshot }
        return Screenshot(cgImage: flattened, screenRect: screenshot.screenRect)
    }

    func undo() {
        guard !annotations.isEmpty else { return }
        movingIndex = nil
        annotations.removeLast()
        state.count = annotations.count
        needsDisplay = true
    }

    // MARK: 鼠标

    private func imagePoint(of event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x / zoom, y: point.y / zoom)
    }

    /// 鼠标按下的位置抓住了哪一处标注。后画的在上面，所以从后往前找。
    private func grabbedAnnotation(at point: CGPoint) -> Int? {
        // 贴图被放大缩小后，"离线多近算抓住"要按屏幕上看到的距离来算，这里换算回图片坐标。
        let tolerance = 6 / max(zoom, 0.01)
        return annotations.indices.reversed().first {
            annotations[$0].isGrabbed(at: point, tolerance: tolerance, includeMosaic: state.tool != nil)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        let point = imagePoint(of: event)
        // 按在一处已经画好的标注上：这次拖动是挪它，不是画新的，也不是移动整张贴图。
        if event.clickCount < 2, let index = grabbedAnnotation(at: point) {
            movingIndex = index
            moveLast = point
            return
        }
        if state.tool != nil {
            // 正在标注：这次拖动是画一处标注，不是移动贴图。
            dragOrigin = imagePoint(of: event)
            return
        }
        if event.clickCount == 2 {
            window?.close()
        } else {
            window?.performDrag(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let movingIndex, let moveLast, annotations.indices.contains(movingIndex) {
            let current = imagePoint(of: event)
            annotations[movingIndex] = annotations[movingIndex].moved(
                by: CGSize(width: current.x - moveLast.x, height: current.y - moveLast.y)
            )
            self.moveLast = current
            needsDisplay = true
            return
        }
        guard let tool = state.tool, let dragOrigin else { return }
        let current = imagePoint(of: event)
        let dragged = CGRect(
            x: min(dragOrigin.x, current.x), y: min(dragOrigin.y, current.y),
            width: abs(dragOrigin.x - current.x), height: abs(dragOrigin.y - current.y)
        )
        // 箭头和方框用用户现在选的颜色和粗细。
        let style = AnnotationStyleStore.shared.current
        switch tool {
        case .arrow:
            draft = .arrow(from: dragOrigin, to: current, style: style)
        case .rectangle:
            draft = .rectangle(dragged, style: style)
        case .mosaic:
            draft = .mosaic(dragged)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        movingIndex = nil
        moveLast = nil
        if let draft {
            annotations.append(draft)
            state.count = annotations.count
        }
        draft = nil
        dragOrigin = nil
        needsDisplay = true
    }

    /// 滚轮缩放；按住 ⌥ 滚轮调透明度。
    override func scrollWheel(with event: NSEvent) {
        // 刚截完、按钮条还在旁边时不缩放，免得按钮条对不上位置。
        guard !isPending, let window else { return }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.004 : 0.06)
        guard delta != 0 else { return }

        if event.modifierFlags.contains(.option) {
            window.alphaValue = min(max(window.alphaValue + delta, 0.15), 1)
            return
        }

        // 以窗口中心为准缩放，范围是原大小的 0.2 到 5 倍。
        let newZoom = min(max(zoom * (1 + delta), 0.2), 5)
        let newSize = NSSize(width: imageSize.width * newZoom, height: imageSize.height * newZoom)
        let frame = window.frame
        window.setFrame(NSRect(
            x: frame.midX - newSize.width / 2, y: frame.midY - newSize.height / 2,
            width: newSize.width, height: newSize.height
        ), display: true)
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        add(String(localized: "复制"), #selector(copyImage), to: menu)
        add(String(localized: "保存到文件"), #selector(saveImage), to: menu)
        menu.addItem(.separator())
        add(String(localized: "画箭头"), #selector(useArrow), to: menu).state = state.tool == .arrow ? .on : .off
        add(String(localized: "画方框"), #selector(useRectangle), to: menu).state = state.tool == .rectangle ? .on : .off
        add(String(localized: "打码"), #selector(useMosaic), to: menu).state = state.tool == .mosaic ? .on : .off
        if state.tool != nil {
            add(String(localized: "结束标注"), #selector(stopAnnotating), to: menu)
        }
        if !annotations.isEmpty {
            add(String(localized: "撤销上一处标注"), #selector(undoLast), to: menu)
        }
        // 箭头和方框的颜色、粗细。选了之后会记住。
        let styles = AnnotationStyleStore.shared
        let colorMenu = NSMenu()
        for (index, color) in AnnotationStyleStore.palette.enumerated() {
            let item = add(color.name, #selector(pickColor(_:)), to: colorMenu)
            item.tag = index
            item.state = index == styles.colorIndex ? .on : .off
        }
        menu.addItem(withTitle: String(localized: "标注颜色"), action: nil, keyEquivalent: "").submenu = colorMenu
        let widthMenu = NSMenu()
        for (index, width) in AnnotationStyleStore.widths.enumerated() {
            let item = add(width.name, #selector(pickWidth(_:)), to: widthMenu)
            item.tag = index
            item.state = index == styles.widthIndex ? .on : .off
        }
        menu.addItem(withTitle: String(localized: "标注粗细"), action: nil, keyEquivalent: "").submenu = widthMenu
        menu.addItem(.separator())
        for percent in [100, 75, 50, 25] {
            let item = add(String(localized: "透明度 \(percent)%"), #selector(setOpacity(_:)), to: menu)
            item.tag = percent
        }
        add(String(localized: "恢复原始大小"), #selector(resetSize), to: menu)
        menu.addItem(.separator())
        add(String(localized: "关闭"), #selector(closeThis), to: menu)
        add(String(localized: "关闭全部贴图"), #selector(closeAll), to: menu)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    override func keyDown(with event: NSEvent) {
        if let onKeyDown, onKeyDown(event.keyCode) {
            return
        }
        let keyCode = Int(event.keyCode)
        if keyCode == kVK_ANSI_Z, event.modifierFlags.contains(.command) {
            undo()
        } else if keyCode == kVK_Escape {
            // 正在标注时，Esc 先退出标注；再按一次才关闭贴图。
            if state.tool != nil {
                state.tool = nil
            } else {
                window?.close()
            }
        } else {
            super.keyDown(with: event)
        }
    }

    @objc private func copyImage() { if let image = rendered() { onCopy(image) } }
    @objc private func saveImage() { if let image = rendered() { onSave(image) } }
    @objc private func useArrow() { state.tool = .arrow }
    @objc private func useRectangle() { state.tool = .rectangle }
    @objc private func useMosaic() { state.tool = .mosaic }
    @objc private func pickColor(_ sender: NSMenuItem) { AnnotationStyleStore.shared.setColor(index: sender.tag) }
    @objc private func pickWidth(_ sender: NSMenuItem) { AnnotationStyleStore.shared.setWidth(index: sender.tag) }
    @objc private func stopAnnotating() { state.tool = nil }
    @objc private func undoLast() { undo() }
    @objc private func closeThis() { window?.close() }
    @objc private func closeAll() { onCloseAll() }

    @objc private func setOpacity(_ sender: NSMenuItem) {
        window?.alphaValue = CGFloat(sender.tag) / 100
    }

    @objc private func resetSize() {
        guard let window else { return }
        let frame = window.frame
        window.setFrame(NSRect(
            x: frame.midX - imageSize.width / 2, y: frame.midY - imageSize.height / 2,
            width: imageSize.width, height: imageSize.height
        ), display: true)
        needsDisplay = true
    }
}
