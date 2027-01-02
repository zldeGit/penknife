import AppKit
import CryptoKit
import ImageIO

/// 从剪贴板里认出来的内容：一段文字，或一张图。剪贴板历史和 AI 指令共用同一套判断。
enum PasteboardContent {
    case text(String)
    /// PNG 格式的图片。
    case image(Data)

    /// 没有文字也没有图片时返回 nil。
    @MainActor
    static func read(_ pasteboard: NSPasteboard) -> PasteboardContent? {
        let types = pasteboard.types ?? []
        // 在访达里复制文件时，剪贴板里放的是文件的位置。这类不要：拿到的只会是文件名或图标，没有用处。
        guard !types.contains(.fileURL) else { return nil }

        let hasImage = types.contains(.png) || types.contains(.tiff)
        let string = pasteboard.string(forType: .string) ?? ""
        let hasText = !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        // 文字和图片同时存在时要判断用户复制的到底是哪个：
        // - 表格、文档类软件复制文字时，会顺带附一张"长什么样"的图。这时要的是文字。
        // - 浏览器里"拷贝图像"时，会顺带附上图片的网址。这时要的是图。
        // 所以：附带的文字只是一个网址，就按图片算；其他情况按文字算。
        if hasText, !(hasImage && isBareURL(string)) {
            return .text(string)
        }
        if hasImage,
           let data = pasteboard.data(forType: .png) ?? pngData(fromTIFF: pasteboard.data(forType: .tiff)) {
            return .image(data)
        }
        return nil
    }

    /// 替用户按过 ⌘C 之后，从剪贴板里取出他选中的文字。其实没选中时返回 nil。
    @MainActor
    static func selectedText(copiedTo pasteboard: NSPasteboard) -> String? {
        // 在访达里会复制到文件，那不是选中的文字。
        guard pasteboard.types?.contains(.fileURL) != true, !isWholeLineCopy(pasteboard),
              let text = pasteboard.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text
    }

    /// 有的编辑器没选中时按 ⌘C 会复制光标所在的整行。它们会在剪贴板里留个标记，靠它认出来。
    /// 2027-01-01 核对过：VS Code 的标记名来自它的公开源码，Zed 的来自本机安装的程序。
    /// JetBrains 的编辑器没有查到标记，认不出来。
    @MainActor
    private static func isWholeLineCopy(_ pasteboard: NSPasteboard) -> Bool {
        // VS Code 和用它改的编辑器：网页类应用的自定义内容都装在这一项里，按两个字节一个字符存。
        if let data = pasteboard.data(forType: .init("org.chromium.web-custom-data")),
           let mark = "\"isFromEmptySelection\":true".data(using: .utf16LittleEndian),
           data.range(of: mark) != nil {
            return true
        }
        // Zed：每个光标一条记录。有任何一条是真选中的，就不算整行复制。
        if let data = pasteboard.data(forType: .init("zed-metadata")) {
            return data.range(of: Data("\"is_entire_line\":true".utf8)) != nil
                && data.range(of: Data("\"is_entire_line\":false".utf8)) == nil
        }
        return false
    }

    /// 整段文字是不是只有一个网址（没有空格和换行）。
    private static func isBareURL(_ string: String) -> Bool {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace) else { return false }
        return ["http://", "https://", "file://", "data:"].contains { trimmed.hasPrefix($0) }
    }

    private static func pngData(fromTIFF data: Data?) -> Data? {
        guard let data, let bitmap = NSBitmapImageRep(data: data) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}

/// 剪贴板某一刻的全部内容（每一项的每一种格式），用来在临时借用之后恢复原样。
@MainActor
struct PasteboardSnapshot {
    private let items: [[NSPasteboard.PasteboardType: Data]]

    init(_ pasteboard: NSPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            var contents: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                // "别记录我"这类标记有时只有名字、没有内容。名字也要留住，否则恢复之后密码就像普通文字了。
                contents[type] = item.data(forType: type) ?? (PasteboardGuard.markers.contains(type) ? Data() : nil)
            }
            return contents
        }
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        pasteboard.writeObjects(items.map { contents in
            let item = NSPasteboardItem()
            for (type, data) in contents {
                item.setData(data, forType: type)
            }
            return item
        })
    }
}

/// 图片的指纹，和发给 AI 之前的压缩。
enum ImageForAI {
    /// 发给 AI 的图，长边最多这么多像素。
    /// 图越大，上传越慢、AI 处理越贵，而这个尺寸对看清文字和界面已经够用。
    private static let maxPixels = 1600

    /// 内容一样的图，指纹就一样。
    static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// 从图片文件的内容直接解码出缩小后的图，再压成 JPEG，不把整张大图读进内存。
    static func jpeg(from data: Data) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return jpeg(from: image)
    }

    /// 长边超过上限的先缩小，再压成 JPEG。JPEG 没有透明，透明的地方垫成白色，否则会变黑、盖住黑字。
    static func jpeg(from image: CGImage) -> Data? {
        let ratio = min(1, CGFloat(maxPixels) / CGFloat(max(image.width, image.height)))
        let width = max(1, Int(CGFloat(image.width) * ratio))
        let height = max(1, Int(CGFloat(image.height) * ratio))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        let area = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(area)
        context.interpolationQuality = .high
        context.draw(image, in: area)
        guard let flattened = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: flattened)
            .representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }
}
