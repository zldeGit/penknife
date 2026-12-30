import AppKit
import CoreVideo
import IOSurface
import QuartzCore

/// 底图只提交一次。遮罩和指示线只需要纯色图层，文字才需要小块位图。
@MainActor
final class SelectionLayers {
    let root = CALayer()
    private let shades = (0..<4).map { _ in CALayer() }
    private let border = CALayer()
    private let horizontal = CALayer()
    private let vertical = CALayer()
    private let dimensions: Badge
    private let colorTag: Badge

    private var lastRect: CGRect?
    private var wasDragging = false
    private var lastMouse: CGPoint?

    init(screen: FrozenScreen) {
        let scale = CGFloat(screen.image.width) / screen.frame.width
        dimensions = Badge(scale: scale, hasSwatch: false)
        colorTag = Badge(scale: scale, hasSwatch: true)

        root.frame = CGRect(origin: .zero, size: screen.frame.size)
        root.contentsScale = scale
        root.contents = Self.displayContents(for: screen.image)
        root.isOpaque = true
        root.masksToBounds = true
        for shade in shades {
            shade.backgroundColor = NSColor.black.withAlphaComponent(0.28).cgColor
            root.addSublayer(shade)
        }
        shades[0].frame = root.bounds
        root.addSublayer(border)
        root.addSublayer(dimensions.layer)
        for line in [horizontal, vertical] {
            line.backgroundColor = NSColor.white.withAlphaComponent(0.55).cgColor
            root.addSublayer(line)
        }
        root.addSublayer(colorTag.layer)
    }

    /// 直接交给图层的 CGImage 在连续截图时可能留下多份整屏缓存。
    /// 用原分辨率和原色彩空间一次性写入可由合成器直接使用的 IOSurface。
    /// 这份缓冲只负责显示，取色和裁图始终读取原图。分配失败仍可直接显示原图。
    private static func displayContents(for image: CGImage) -> AnyObject {
        guard image.bitsPerComponent == 8, let space = image.colorSpace, space.model == .rgb,
              let profile = space.copyPropertyList(),
              let surface = IOSurface(properties: [
                  .width: image.width, .height: image.height, .bytesPerElement: 4,
                  .pixelFormat: kCVPixelFormatType_32BGRA
              ]), surface.lock(options: [], seed: nil) == 0
        else { return image }
        defer { surface.unlock(options: [], seed: nil) }

        let format = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(
            data: surface.baseAddress, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow, space: space, bitmapInfo: format
        ) else { return image }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.flush()
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, profile)
        return surface
    }

    func clearImage() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.contents = nil
        CATransaction.commit()
    }

    func update(
        rect: CGRect?, dragging: Bool, mouse: CGPoint?,
        color: @autoclosure () -> (hex: String, color: NSColor)?
    ) {
        let pointer = dragging || rect == nil ? nil : mouse
        let selectionChanged = lastRect != rect || wasDragging != dragging
        guard selectionChanged || pointer != lastMouse else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if selectionChanged {
            updateSelection(rect, dragging: dragging)
            lastRect = rect
            wasDragging = dragging
        }
        if pointer != lastMouse {
            updatePointer(pointer, color: pointer == nil ? nil : color())
            lastMouse = pointer
        }
    }

    private func updateSelection(_ rect: CGRect?, dragging: Bool) {
        let bounds = root.bounds
        let r = rect ?? .zero
        // 四块互不重叠，中央留空。拖动时只改位置和尺寸，不生成全屏蒙版。
        shades[0].frame = CGRect(x: 0, y: r.maxY, width: bounds.width, height: bounds.height - r.maxY)
        shades[1].frame = CGRect(x: 0, y: 0, width: bounds.width, height: r.minY)
        shades[2].frame = CGRect(x: 0, y: r.minY, width: r.minX, height: r.height)
        shades[3].frame = CGRect(x: r.maxX, y: r.minY, width: bounds.width - r.maxX, height: r.height)
        border.frame = r
        border.borderWidth = dragging ? 1 : 2
        border.borderColor = (dragging ? NSColor.white : NSColor.systemBlue).cgColor
        dimensions.layer.isHidden = rect == nil
        guard rect != nil else { return }

        dimensions.setText("\(Int(r.width)) × \(Int(r.height))")
        let height = dimensions.layer.bounds.height
        let y = r.maxY + 4 + height > bounds.maxY ? r.maxY - height - 6 : r.maxY + 4
        dimensions.layer.frame.origin = CGPoint(x: r.minX + 4, y: y)
    }

    private func updatePointer(_ point: CGPoint?, color: (hex: String, color: NSColor)?) {
        horizontal.isHidden = point == nil
        vertical.isHidden = point == nil
        colorTag.layer.isHidden = color == nil
        guard let point else { return }
        let bounds = root.bounds
        horizontal.frame = CGRect(x: 0, y: point.y.rounded(), width: bounds.width, height: 1)
        vertical.frame = CGRect(x: point.x.rounded(), y: 0, width: 1, height: bounds.height)
        guard let color else { return }

        colorTag.setText(String(localized: "\(color.hex)  按 C 复制"), swatch: color.color)
        let size = colorTag.layer.bounds.size
        var x = point.x + 16, y = point.y - size.height - 16
        if x + size.width > bounds.maxX { x = point.x - size.width - 16 }
        if y < 0 { y = point.y + 16 }
        colorTag.layer.frame.origin = CGPoint(x: x.rounded(), y: y.rounded())
    }

    /// 内容不变时复用已排版的文字，鼠标经过同一颜色只需挪动标签。
    @MainActor
    private final class Badge {
        let layer = CALayer()
        private let text = CATextLayer()
        private let swatch: CALayer?
        private let font: NSFont
        private var value = ""

        init(scale: CGFloat, hasSwatch: Bool) {
            font = hasSwatch ? .monospacedSystemFont(ofSize: 11, weight: .medium)
                             : .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            swatch = hasSwatch ? CALayer() : nil
            layer.backgroundColor = NSColor.black.withAlphaComponent(hasSwatch ? 0.75 : 0.7).cgColor
            layer.cornerRadius = hasSwatch ? 5 : 4
            if let swatch {
                swatch.borderWidth = 1
                swatch.borderColor = NSColor.white.withAlphaComponent(0.8).cgColor
                layer.addSublayer(swatch)
            }
            text.contentsScale = scale
            layer.addSublayer(text)
        }

        func setText(_ string: String, swatch color: NSColor? = nil) {
            guard string != value else { return }
            value = string
            let label = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: NSColor.white])
            let size = label.size()
            let width = ceil(size.width), height = ceil(size.height)
            text.string = label
            text.frame = CGRect(x: swatch == nil ? 5 : 24, y: swatch == nil ? 2 : 4, width: width, height: height)
            layer.bounds.size = CGSize(width: width + (swatch == nil ? 10 : 30), height: height + (swatch == nil ? 4 : 8))
            if let swatch {
                swatch.backgroundColor = color?.cgColor
                swatch.frame = CGRect(x: 6, y: layer.bounds.midY - 6, width: 12, height: 12)
            }
        }
    }
}
