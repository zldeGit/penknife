import AppKit

/// 查某个程序现在有没有窗口显示在屏幕上。
/// 只看窗口属于谁、多大、在哪一层，不读窗口里的内容，所以不需要"屏幕录制"授权。
enum OnScreenWindows {
    /// - Parameter normalLayerOnly: true 时只算普通窗口（文档、主窗口这类）；
    ///   false 时浮在最上层的面板（例如聚焦的搜索框）也算。
    static func exists(ownedBy pid: pid_t, normalLayerOnly: Bool) -> Bool {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { window in
            guard (window[kCGWindowOwnerPID as String] as? pid_t) == pid else { return false }
            if normalLayerOnly, (window[kCGWindowLayer as String] as? Int) != 0 { return false }
            // 太小的不算：菜单栏图标之类的小东西也是"窗口"。
            let bounds = window[kCGWindowBounds as String] as? [String: CGFloat]
            return (bounds?["Width"] ?? 0) >= 60 && (bounds?["Height"] ?? 0) >= 60
        }
    }
}
