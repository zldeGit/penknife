import Foundation

/// 可以对窗口做的每一种摆放动作。
enum WindowAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf
    case maximize
    case compactCenter
    case center
    case nextDisplay

    var id: String { rawValue }

    /// “缩小居中”之后，窗口占屏幕可用区域的比例：宽六成、高七成。
    /// 这个大小放得下大多数窗口的内容，四周又留出一圈，能看到后面的东西。想调就改这两个数。
    static let compactWidthRatio: CGFloat = 0.6
    static let compactHeightRatio: CGFloat = 0.7

    var title: String {
        switch self {
        case .leftHalf: "左半屏"
        case .rightHalf: "右半屏"
        case .topHalf: "上半屏"
        case .bottomHalf: "下半屏"
        case .maximize: "最大化"
        case .compactCenter: "缩小居中"
        case .center: "居中"
        case .nextDisplay: "移到下一块显示器"
        }
    }

    /// 设置页里名称下面的一句说明。
    var detail: String {
        switch self {
        case .leftHalf: "窗口占满屏幕左边一半"
        case .rightHalf: "窗口占满屏幕右边一半"
        case .topHalf: "窗口占满屏幕上边一半"
        case .bottomHalf: "窗口占满屏幕下边一半"
        case .maximize: "窗口铺满屏幕的可用区域，菜单栏和程序坞仍然看得见（不是系统的全屏）"
        case .compactCenter: "窗口缩成屏幕的六成宽、七成高，放在正中间。和“最大化”相反，用来把铺满的窗口收回来"
        case .center: "窗口挪到屏幕正中间，大小不变"
        case .nextDisplay: "窗口挪到另一块显示器上，位置和大小按比例保持"
        }
    }

    var systemImage: String {
        switch self {
        case .leftHalf: "rectangle.lefthalf.filled"
        case .rightHalf: "rectangle.righthalf.filled"
        case .topHalf: "rectangle.tophalf.filled"
        case .bottomHalf: "rectangle.bottomhalf.filled"
        case .maximize: "rectangle.fill"
        case .compactCenter: "rectangle.inset.filled"
        case .center: "rectangle.center.inset.filled"
        case .nextDisplay: "rectangle.on.rectangle"
        }
    }
}
