import AppKit
import ApplicationServices

/// 检测窗口里面的区域：鼠标指着的是哪个界面元素（图片、按钮、侧边栏、输入框……），它在屏幕上占哪一块。
///
/// 用的是系统的"辅助功能"接口，也就是读屏软件用来了解界面结构的那套接口。
/// 每个应用把自己的界面组织成一层套一层的结构（窗口 › 侧边栏 › 列表 › 某一行 › 文字），这里顺着它往上走。
/// 没有辅助功能授权时，仍可用定格时的窗口位置和图像中的矩形边界。
@MainActor
enum ElementDetector {
    static var isAvailable: Bool {
        AXIsProcessTrusted()
    }

    /// 趁选框尚未出现，先读鼠标所在的层级，再读附近的菜单项和同级控件。
    /// 只留下矩形，不持有其他应用的界面对象，也不读取文字。
    static func snapshot(at point: NSPoint, pid: pid_t, within windowRect: NSRect) -> [NSRect] {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.04
        return frames(at: point, pid: pid, within: windowRect, snapshotDeadline: deadline)
    }

    /// 鼠标所指位置上的各层区域，从最细的那一层到最粗的那一层排列（不含窗口本身）。
    ///
    /// - Parameters:
    ///   - point: 鼠标位置，屏幕坐标（原点在主屏幕左下角）。
    ///   - pid: 鼠标下面那个窗口属于哪个程序。
    ///   - windowRect: 那个窗口的位置，屏幕坐标。检测到的区域超出窗口的部分会被裁掉。
    static func frames(
        at point: NSPoint, pid: pid_t, within windowRect: NSRect, snapshotDeadline: TimeInterval? = nil
    ) -> [NSRect] {
        guard isAvailable else { return [] }
        AccessibilityTimeout.applyOnce()

        // 辅助功能接口的坐标原点在主屏幕左上角、向下为正，和界面框架的坐标上下相反。
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let application = AXUIElementCreateApplication(pid)
        if snapshotDeadline != nil { AXUIElementSetMessagingTimeout(application, 0.025) }
        var hit: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(
            application, Float(point.x), Float(primaryHeight - point.y), &hit
        )
        guard status == .success, var element = hit else { return [] }

        func screenRect(_ frame: CGRect) -> NSRect {
            NSRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
                .intersection(windowRect).integral
        }

        var result: [NSRect] = []
        var parents: [AXUIElement] = []
        // 最多往上走 20 层，防止个别应用的结构成环。
        for _ in 0..<20 {
            if let snapshotDeadline {
                if ProcessInfo.processInfo.systemUptime >= snapshotDeadline { break }
                AXUIElementSetMessagingTimeout(element, 0.025)
            }
            let info = describe(element)
            // 走到窗口这一层就停，窗口本身由调用方处理。
            if info.role == kAXWindowRole || info.role == kAXApplicationRole {
                break
            }
            if let frame = info.frame {
                let rect = screenRect(frame)
                if rect.contains(point), isUseful(rect, after: result.last, windowRect: windowRect) {
                    result.append(rect)
                }
            }
            guard let parent = info.parent else { break }
            if snapshotDeadline != nil { parents.append(parent) }
            element = parent
        }
        guard let snapshotDeadline else { return result }

        // 从最近的父容器开始。不要遍历整棵树，长列表和大网页也不能拖住截图。
        for parent in parents.prefix(6) {
            guard ProcessInfo.processInfo.systemUptime < snapshotDeadline else { break }
            AXUIElementSetMessagingTimeout(parent, 0.015)
            for child in visibleChildren(of: parent) {
                guard ProcessInfo.processInfo.systemUptime < snapshotDeadline else { break }
                AXUIElementSetMessagingTimeout(child, 0.015)
                guard let frame = describe(child).frame else { continue }
                let rect = screenRect(frame)
                guard !rect.contains(point), isUseful(rect, after: nil, windowRect: windowRect),
                      !result.contains(where: { isNearlyEqual($0, rect) }) else { continue }
                result.append(rect)
            }
        }
        return result.sorted { $0.width * $0.height < $1.width * $1.height }
    }

    private static func visibleChildren(of parent: AXUIElement) -> [AXUIElement] {
        for attribute in [kAXVisibleChildrenAttribute, kAXChildrenAttribute] {
            var values: CFArray?
            if AXUIElementCopyAttributeValues(parent, attribute as CFString, 0, 32, &values) == .success,
               let children = values as? [AXUIElement] {
                return children
            }
        }
        return []
    }

    /// 太小的、和上一层几乎一样大的、和整个窗口几乎一样大的，都不单独算一层。
    private static func isUseful(_ rect: NSRect, after previous: NSRect?, windowRect: NSRect) -> Bool {
        guard rect.width >= 16, rect.height >= 16 else { return false }
        if let previous, isNearlyEqual(rect, previous) { return false }
        return !isNearlyEqual(rect, windowRect)
    }

    static func isNearlyEqual(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2
            && abs(a.width - b.width) <= 4 && abs(a.height - b.height) <= 4
    }

    /// 一次问清一个元素的三样东西：它是什么类型、占哪一块、上一层是谁。合成一次询问是为了快。
    private static func describe(_ element: AXUIElement) -> (role: String?, frame: CGRect?, parent: AXUIElement?) {
        let attributes = [kAXRoleAttribute, "AXFrame", kAXParentAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &values) == .success,
              let list = values as? [AnyObject], list.count == 3
        else { return (nil, nil, nil) }

        let role = list[0] as? String

        var frame: CGRect?
        if CFGetTypeID(list[1]) == AXValueGetTypeID() {
            var rect = CGRect.zero
            // 某一项问不到时，系统在这个位置放的是一个"错误"值，下面的取值会失败，frame 保持为空。
            if AXValueGetValue(list[1] as! AXValue, .cgRect, &rect) {
                frame = rect
            }
        }

        var parent: AXUIElement?
        if CFGetTypeID(list[2]) == AXUIElementGetTypeID() {
            parent = (list[2] as! AXUIElement)
        }
        return (role, frame, parent)
    }
}
