import AppKit
import Observation

/// 在图上做标注的几种工具。
enum AnnotationTool {
    /// 画箭头。
    case arrow
    /// 画一个方框，把某一块圈出来。
    case rectangle
    /// 打码：把一块区域变成一格一格的色块，看不出原来的内容。
    case mosaic
}

/// 画在图上的一处标注。坐标是"图片坐标"：单位是屏幕上的点，原点在图片左下角，范围就是图片原本的显示大小。
/// 贴图被放大缩小后，标注跟着图片一起缩放，所以不用屏幕坐标。
enum Annotation {
    case arrow(from: CGPoint, to: CGPoint, style: AnnotationStyle)
    case rectangle(CGRect, style: AnnotationStyle)
    case mosaic(CGRect)
}

extension Annotation {
    /// 整体挪动一段距离后的样子。
    func moved(by delta: CGSize) -> Annotation {
        switch self {
        case .arrow(let from, let to, let style):
            return .arrow(
                from: CGPoint(x: from.x + delta.width, y: from.y + delta.height),
                to: CGPoint(x: to.x + delta.width, y: to.y + delta.height),
                style: style
            )
        case .rectangle(let rect, let style):
            return .rectangle(rect.offsetBy(dx: delta.width, dy: delta.height), style: style)
        case .mosaic(let rect):
            return .mosaic(rect.offsetBy(dx: delta.width, dy: delta.height))
        }
    }

    /// 鼠标按在这个位置，算不算"抓住"了这处标注。
    /// - 方框：按在边线附近才算。按在框里面不算，因为框里面是空的，用户可能是想在里面再画别的，或者拖动整张贴图。
    /// - 箭头：按在线附近才算。
    /// - 打码块：按在块里面就算，但只在正在标注时才抓（见 includeMosaic），否则会妨碍拖动整张贴图。
    /// - Parameter tolerance: 离线多近算"附近"，单位是图片坐标里的点。
    func isGrabbed(at point: CGPoint, tolerance: CGFloat, includeMosaic: Bool) -> Bool {
        switch self {
        case .rectangle(let rect, let style):
            let reach = tolerance + style.lineWidth / 2
            let outer = rect.insetBy(dx: -reach, dy: -reach)
            let inner = rect.insetBy(dx: reach, dy: reach)
            guard outer.contains(point) else { return false }
            // 框太小、里面已经没有"空的部分"时，整块都算边线。
            return inner.width <= 0 || inner.height <= 0 || !inner.contains(point)
        case .arrow(let from, let to, let style):
            return Self.distance(from: point, toSegment: from, to) <= tolerance + style.lineWidth / 2
        case .mosaic(let rect):
            return includeMosaic && rect.contains(point)
        }
    }

    /// 一个点到一条线段的最短距离。
    private static func distance(from point: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(point.x - a.x, point.y - a.y) }
        // 点在线段上的垂足位置，限制在线段两端之间。
        let t = min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared, 0), 1)
        return hypot(point.x - (a.x + t * dx), point.y - (a.y + t * dy))
    }
}

/// 箭头和方框的样子：什么颜色、线多粗。每一处标注画下去时把当时的样子带在身上，
/// 之后再改颜色粗细，只影响新画的，不影响已经画好的。
struct AnnotationStyle: Sendable {
    var red: CGFloat
    var green: CGFloat
    var blue: CGFloat
    var lineWidth: CGFloat

    var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
}

/// 用户选的标注颜色和粗细。选过之后记在系统的偏好设置里，下次打开还是上次选的。
/// 箭头和方框共用这一份。
@MainActor
@Observable
final class AnnotationStyleStore {
    static let shared = AnnotationStyleStore()

    struct PaletteColor {
        let name: String
        let red: CGFloat
        let green: CGFloat
        let blue: CGFloat

        var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    }

    static let palette: [PaletteColor] = [
        PaletteColor(name: String(localized: "红"), red: 1.00, green: 0.23, blue: 0.19),
        PaletteColor(name: String(localized: "橙"), red: 1.00, green: 0.58, blue: 0.00),
        PaletteColor(name: String(localized: "黄"), red: 1.00, green: 0.80, blue: 0.00),
        PaletteColor(name: String(localized: "绿"), red: 0.20, green: 0.78, blue: 0.35),
        PaletteColor(name: String(localized: "蓝"), red: 0.00, green: 0.48, blue: 1.00),
        PaletteColor(name: String(localized: "紫"), red: 0.69, green: 0.32, blue: 0.87),
        PaletteColor(name: String(localized: "黑"), red: 0.00, green: 0.00, blue: 0.00),
        PaletteColor(name: String(localized: "白"), red: 1.00, green: 1.00, blue: 1.00),
    ]

    static let widths: [(name: String, value: CGFloat)] = [(String(localized: "细"), 2), (String(localized: "中"), 4), (String(localized: "粗"), 7)]

    private(set) var colorIndex: Int
    private(set) var widthIndex: Int

    private static let colorKey = "screenshot.annotation.colorIndex"
    private static let widthKey = "screenshot.annotation.widthIndex"

    private init() {
        let defaults = UserDefaults.standard
        // 第一次用：红色、中等粗细。
        let savedColor = defaults.object(forKey: Self.colorKey) as? Int ?? 0
        let savedWidth = defaults.object(forKey: Self.widthKey) as? Int ?? 1
        colorIndex = Self.palette.indices.contains(savedColor) ? savedColor : 0
        widthIndex = Self.widths.indices.contains(savedWidth) ? savedWidth : 1
    }

    var color: PaletteColor { Self.palette[colorIndex] }

    /// 现在选的样子。新画的箭头和方框用它。
    var current: AnnotationStyle {
        AnnotationStyle(
            red: color.red, green: color.green, blue: color.blue, lineWidth: Self.widths[widthIndex].value
        )
    }

    func setColor(index: Int) {
        guard Self.palette.indices.contains(index) else { return }
        colorIndex = index
        UserDefaults.standard.set(index, forKey: Self.colorKey)
    }

    func setWidth(index: Int) {
        guard Self.widths.indices.contains(index) else { return }
        widthIndex = index
        UserDefaults.standard.set(index, forKey: Self.widthKey)
    }
}

/// 一张贴图当前的标注状态。按钮条和贴图窗口共用它：按钮条据此高亮正在用的工具。
@MainActor
@Observable
final class AnnotationState {
    /// 正在用的工具；nil 表示没在标注，这时拖动图片是移动它。
    var tool: AnnotationTool?
    /// 已经画了几处标注。
    var count = 0
}

/// 画标注，以及把标注"压"进图片本身。
enum AnnotationRenderer {
    /// 在给定的画布上画出这些标注。调用前画布的坐标要已经换成图片坐标。
    /// - Parameter base: 原图。打码要从它上面取像素。
    static func draw(
        _ annotations: [Annotation], in context: CGContext, base: CGImage, imageSize: CGSize
    ) {
        for annotation in annotations {
            switch annotation {
            case .arrow(let from, let to, let style):
                drawArrow(from: from, to: to, style: style, in: context)
            case .rectangle(let rect, let style):
                drawRectangle(rect, style: style, in: context)
            case .mosaic(let rect):
                drawMosaic(rect, in: context, base: base, imageSize: imageSize)
            }
        }
    }

    /// 把标注画进原图，得到一张新的图。复制、保存、发给 AI 时用它，这样导出的图里带着标注。
    /// 打码的地方像素被真的改掉了，从导出的图里恢复不出原来的内容。
    static func flatten(base: CGImage, imageSize: CGSize, annotations: [Annotation]) -> CGImage? {
        guard !annotations.isEmpty, imageSize.width > 0, imageSize.height > 0 else { return base }
        let colorSpace = base.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(
            data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: bitmapInfo
        ) ?? CGContext(
            // 个别显示器的颜色空间不能直接用来建画布，退回到通用的 sRGB。
            data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: bitmapInfo
        ) else { return nil }

        context.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        // 画布是按像素建的，标注的坐标是按点记的，这里换算一下。
        context.scaleBy(
            x: CGFloat(base.width) / imageSize.width, y: CGFloat(base.height) / imageSize.height
        )
        draw(annotations, in: context, base: base, imageSize: imageSize)
        return context.makeImage()
    }

    private static func drawRectangle(_ rect: CGRect, style: AnnotationStyle, in context: CGContext) {
        guard rect.width >= 2, rect.height >= 2 else { return }
        context.saveGState()
        context.setStrokeColor(style.cgColor)
        context.setLineWidth(style.lineWidth)
        context.setLineJoin(.round)
        context.stroke(rect)
        context.restoreGState()
    }

    private static func drawArrow(
        from: CGPoint, to: CGPoint, style: AnnotationStyle, in context: CGContext
    ) {
        let dx = to.x - from.x
        let dy = to.y - from.y
        let length = hypot(dx, dy)
        guard length > 2 else { return }

        let lineWidth = style.lineWidth
        // 线越粗，箭头的三角形也跟着变大，比例才协调。
        let headLength = min(max(12, lineWidth * 4.5), length * 0.6)
        let angle = atan2(dy, dx)
        // 线只画到箭头三角形的底边，免得线头从箭头尖上冒出来。
        let shaftEnd = CGPoint(
            x: to.x - cos(angle) * headLength * 0.8, y: to.y - sin(angle) * headLength * 0.8
        )

        context.saveGState()
        context.setStrokeColor(style.cgColor)
        context.setFillColor(style.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.move(to: from)
        context.addLine(to: shaftEnd)
        context.strokePath()

        let spread = CGFloat.pi / 7
        context.move(to: to)
        context.addLine(to: CGPoint(
            x: to.x - cos(angle - spread) * headLength, y: to.y - sin(angle - spread) * headLength
        ))
        context.addLine(to: CGPoint(
            x: to.x - cos(angle + spread) * headLength, y: to.y - sin(angle + spread) * headLength
        ))
        context.closePath()
        context.fillPath()
        context.restoreGState()
    }

    /// 打码的做法：把这块区域缩成很小的一张图（每 10 个点缩成 1 个像素），再不加平滑地放大回去。
    /// 放大后每个像素变成一个色块，原来的细节在缩小那一步就丢掉了。
    private static func drawMosaic(
        _ rect: CGRect, in context: CGContext, base: CGImage, imageSize: CGSize
    ) {
        let rect = rect.intersection(CGRect(origin: .zero, size: imageSize))
        guard rect.width >= 2, rect.height >= 2 else { return }

        // 原图的像素坐标原点在左上角，和图片坐标上下相反。
        let scaleX = CGFloat(base.width) / imageSize.width
        let scaleY = CGFloat(base.height) / imageSize.height
        let pixelRect = CGRect(
            x: rect.minX * scaleX, y: (imageSize.height - rect.maxY) * scaleY,
            width: rect.width * scaleX, height: rect.height * scaleY
        ).integral
        guard let cropped = base.cropping(to: pixelRect) else { return }

        let blockSize: CGFloat = 10
        let columns = max(1, Int((rect.width / blockSize).rounded(.up)))
        let rows = max(1, Int((rect.height / blockSize).rounded(.up)))
        guard let small = CGContext(
            data: nil, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        small.interpolationQuality = .medium
        small.draw(cropped, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        guard let blocks = small.makeImage() else { return }

        context.saveGState()
        context.interpolationQuality = .none
        context.draw(blocks, in: rect)
        context.restoreGState()
    }
}
