import AppKit

/// 查某个程序现在有没有普通窗口（文档、主窗口这类）显示在屏幕上。
/// 只看窗口属于谁、多大、在哪一层，不读窗口里的内容，所以不需要"屏幕录制"授权。
enum OnScreenWindows {
    /// 屏幕上的普通窗口各属于哪个程序，从最前面排到最后面。一个程序有几个窗口就出现几次。
    static func ownersFrontToBack() -> [pid_t] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { window in
            (window[kCGWindowLayer as String] as? Int) == 0 ? window[kCGWindowOwnerPID as String] as? pid_t : nil
        }
    }

    static func exists(ownedBy pid: pid_t) -> Bool {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { window in
            guard (window[kCGWindowOwnerPID as String] as? pid_t) == pid else { return false }
            guard (window[kCGWindowLayer as String] as? Int) == 0 else { return false }
            // 太小的不算：菜单栏图标之类的小东西也是"窗口"。
            let bounds = window[kCGWindowBounds as String] as? [String: CGFloat]
            return (bounds?["Width"] ?? 0) >= 60 && (bounds?["Height"] ?? 0) >= 60
        }
    }
}
