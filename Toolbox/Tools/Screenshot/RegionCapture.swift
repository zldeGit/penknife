import AppKit
import ScreenCaptureKit

/// 一张刚截下来的图。图只在内存里，不经过磁盘。
@MainActor
final class Screenshot {
    /// 按屏幕上的实际大小显示用的图。
    let image: NSImage
    /// 这张图在屏幕上原来的位置。
    let screenRect: NSRect

    /// 图片本身（按像素）。标注、提取文字、发给 AI 时从它出发。
    let cgImage: CGImage

    private let bitmap: NSBitmapImageRep

    init(cgImage: CGImage, screenRect: NSRect) {
        self.cgImage = cgImage
        bitmap = NSBitmapImageRep(cgImage: cgImage)
        // 高清屏上图片的像素数是屏幕"点"数的两倍或三倍。
        // 把图片的显示大小设成和选区一样，它才会和屏幕上原来的内容完全重合。
        bitmap.size = screenRect.size
        image = NSImage(size: screenRect.size)
        image.addRepresentation(bitmap)
        self.screenRect = screenRect
    }

    /// PNG 格式的内容，不损失清晰度。只有贴图不需要它，所以等到复制或保存时才生成，生成一次后留着复用。
    private(set) lazy var pngData: Data = bitmap.representation(using: .png, properties: [:]) ?? Data()

    /// JPEG 格式的内容。quality 是压缩质量，1 最清晰、文件最大。
    func jpegData(quality: Double) -> Data? {
        bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    /// 发给 AI 用的图片内容：长边超过 1600 像素的先缩小，再压成 JPEG。
    /// 图越大，上传越慢、AI 处理越贵，而这个尺寸对看清文字和界面已经够用。
    func dataForAI() -> (data: Data, mimeType: String)? {
        let longSide = max(cgImage.width, cgImage.height)
        let limit = 1600
        var source = cgImage
        if longSide > limit {
            let ratio = CGFloat(limit) / CGFloat(longSide)
            let width = max(1, Int(CGFloat(cgImage.width) * ratio))
            let height = max(1, Int(CGFloat(cgImage.height) * ratio))
            if let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                context.interpolationQuality = .high
                context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
                source = context.makeImage() ?? cgImage
            }
        }
        guard let data = NSBitmapImageRep(cgImage: source)
            .representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        else { return nil }
        return (data, "image/jpeg")
    }
}

/// 按下快捷键时一块屏幕的画面和位置。框选、取色、裁图都只读这一帧。
@MainActor
final class FrozenScreen {
    let frame: NSRect
    let image: CGImage
    private var edges: FrozenEdges?

    init(frame: NSRect, image: CGImage) {
        self.frame = frame
        self.image = image
    }

    /// 网页浮层可能既没有独立窗口，也没有辅助功能节点。只在需要时查看定格图的边界。
    func rectangle(at point: NSPoint) -> NSRect? {
        if edges == nil { edges = FrozenEdges(image: image, size: frame.size) }
        let local = NSPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        return edges?.rectangle(at: local)?.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    func discardEdgeCache() {
        edges = nil
    }

    /// 选区相对这块屏幕的左下角，单位是点。贴图的位置仍用全局屏幕坐标。
    func screenshot(in selection: NSRect) -> Screenshot? {
        let bounds = NSRect(origin: .zero, size: frame.size)
        let rect = selection.intersection(bounds)
        guard !rect.isEmpty else { return nil }
        let screenRect = rect.offsetBy(dx: frame.minX, dy: frame.minY)
        if rect == bounds {
            return Screenshot(cgImage: image, screenRect: screenRect)
        }

        // 按实际返回的像素尺寸换算。位图画布和选框的原点都在左下角。
        let scaleX = CGFloat(image.width) / frame.width
        let scaleY = CGFloat(image.height) / frame.height
        let pixels = CGRect(
            x: rect.minX * scaleX, y: rect.minY * scaleY,
            width: rect.width * scaleX, height: rect.height * scaleY
        ).integral

        // 只拷贝选区。直接把 cropping(to:) 的结果拿去贴图会一直占着整屏的像素。
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        func canvas(_ space: CGColorSpace) -> CGContext? {
            CGContext(
                data: nil, width: Int(pixels.width), height: Int(pixels.height),
                bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo
            )
        }
        guard let context = canvas(image.colorSpace ?? sRGB) ?? canvas(sRGB) else { return nil }
        context.draw(image, in: CGRect(
            x: -pixels.minX, y: -pixels.minY, width: CGFloat(image.width), height: CGFloat(image.height)
        ))
        guard let cropped = context.makeImage() else { return nil }
        return Screenshot(cgImage: cropped, screenRect: screenRect)
    }
}

@MainActor
enum RegionCapture {
    /// 在快捷键回调里直接发出所有请求，不能等上一块屏幕返回才截下一块。
    static func freezeScreens(completion: @escaping @MainActor ([FrozenScreen]) -> Void) {
        let screens = NSScreen.screens
        guard let primaryHeight = screens.first?.frame.height else {
            completion([])
            return
        }

        // 结果和超时都在主线程处理。失败后丢弃迟到的回调，不能再弹出选框。
        var frozen: [FrozenScreen] = []
        var remaining = screens.count
        let timeout = Task {
            try? await Task.sleep(for: .seconds(3))
            guard remaining > 0 else { return }
            remaining = 0
            frozen.removeAll()
            Log.info("截取屏幕超时")
            completion([])
        }
        let receive: @MainActor (NSRect, CGImage?) -> Void = { frame, image in
            guard remaining > 0 else { return }
            if let image {
                frozen.append(FrozenScreen(frame: frame, image: image))
                remaining -= 1
            } else {
                remaining = 0
                frozen.removeAll()
            }
            if remaining == 0 {
                timeout.cancel()
                completion(frozen)
            }
        }

        for screen in screens {
            let frame = screen.frame
            // 截屏接口的原点在主屏幕左上角，向下为正。
            let displayRect = CGRect(
                x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height
            )
            let configuration = SCScreenshotConfiguration()
            configuration.showsCursor = false
            configuration.dynamicRange = .sdr
            configuration.width = Int((frame.width * screen.backingScaleFactor).rounded())
            configuration.height = Int((frame.height * screen.backingScaleFactor).rounded())

            // 系统在后台线程交图，只有汇总结果和显示选框需要回主线程。
            SCScreenshotManager.captureScreenshot(rect: displayRect, configuration: configuration) { @Sendable output, error in
                let image = output?.sdrImage
                if image == nil {
                    Log.info("截图失败，屏幕 \(frame)：\(error?.localizedDescription ?? "系统没有返回图片")")
                }
                Task { @MainActor in receive(frame, image) }
            }
        }
    }
}
