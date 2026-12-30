import Foundation

/// 剪贴板历史里的一条记录：一段文字，或一张图片。
struct ClipboardItem: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case text
        case image
    }

    var id = UUID()
    var kind: Kind
    /// 文字内容。图片条目为 nil。
    var text: String?
    /// 图片文件名。图片本身存在磁盘上的 clipboard 文件夹里，内存里只留这个名字。文字条目为 nil。
    var imageFileName: String?
    /// 图片内容的指纹，用来判断"是不是同一张图又复制了一遍"。
    var imageHash: String?
    /// 图片的像素尺寸，列表里显示用。
    var pixelWidth: Int?
    var pixelHeight: Int?
    /// 最近一次被复制（或被粘贴）的时间。
    var date = Date()
    /// 置顶的条目排在最前面，清理旧记录时不会被删。
    var isPinned = false

    /// 列表里显示的预览文字：去掉开头的空白，最多取前 300 个字。
    var preview: String {
        guard let text else { return "图片" }
        let trimmed = text.drop { $0.isWhitespace }
        return String(trimmed.prefix(300))
    }
}
