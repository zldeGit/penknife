import AppKit
import ApplicationServices

/// 真正去挪动窗口的那部分。
///
/// 别的应用的窗口，Penknife 不能直接碰，只能通过系统的"辅助功能"接口去读它的位置大小、再写一个新的进去。
/// 所以需要用户给 Penknife"辅助功能"授权。
///
/// 坐标说明：辅助功能接口的坐标原点在主屏幕左上角、向下为正；
/// 界面框架（NSScreen）的坐标原点在主屏幕左下角、向上为正。
/// 这个文件里所有的计算都统一用前一种（左上角为原点），只在读屏幕信息时换算一次。
@MainActor
enum WindowMover {
    /// 一次摆放的结果，用来决定要不要给用户提示。
    enum Outcome {
        case done
        case noWindow
        case fullScreen
        /// 全屏窗口已经挪到另一块显示器，但没能重新进入全屏。
        case fullScreenNotRestored
        case singleDisplay
        case refused
    }

    /// 对当前最前面的那个窗口执行一个动作。
    static func perform(_ action: WindowAction) async -> Outcome {
        AccessibilityTimeout.applyOnce()

        guard let window = focusedWindow() else { return .noWindow }
        // 系统全屏的窗口独占一个桌面，位置大小改不了。换显示器可以绕一下，其他摆放直接告诉用户。
        if isFullScreen(window) {
            return action == .nextDisplay ? await moveFullScreenToNextDisplay(window) : .fullScreen
        }
        guard let current = frame(of: window) else { return .noWindow }

        let displays = displayAreas()
        guard !displays.isEmpty else { return .noWindow }
        let index = displayIndex(containing: current, in: displays)
        let area = displays[index].visible

        let target: CGRect
        switch action {
        case .leftHalf:
            target = CGRect(x: area.minX, y: area.minY, width: area.width / 2, height: area.height)
        case .rightHalf:
            target = CGRect(x: area.midX, y: area.minY, width: area.width / 2, height: area.height)
        case .topHalf:
            // 左上角为原点时，纵坐标小的是上面。
            target = CGRect(x: area.minX, y: area.minY, width: area.width, height: area.height / 2)
        case .bottomHalf:
            target = CGRect(x: area.minX, y: area.midY, width: area.width, height: area.height / 2)
        case .maximize:
            target = area
        case .compactCenter:
            let width = (area.width * WindowAction.compactWidthRatio).rounded()
            let height = (area.height * WindowAction.compactHeightRatio).rounded()
            target = CGRect(
                x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height
            )
        case .center:
            let width = min(current.width, area.width)
            let height = min(current.height, area.height)
            target = CGRect(
                x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height
            )
        case .nextDisplay:
            guard displays.count > 1 else { return .singleDisplay }
            let next = displays[(index + 1) % displays.count].visible
            target = scaled(current, from: area, to: next)
        }

        return apply(target.integral, to: window) ? .done : .refused
    }

    // MARK: - 全屏窗口换显示器

    /// 全屏的窗口不能直接挪到另一块显示器，只能替用户走一遍：退出全屏、挪过去、再进全屏。
    ///
    /// 进出全屏都有动画，动画没放完时系统会忽略新的请求，所以每一步都等到结果出来再做下一步。
    private static func moveFullScreenToNextDisplay(_ window: AXUIElement) async -> Outcome {
        let displays = displayAreas()
        guard displays.count > 1 else { return .singleDisplay }
        guard let current = frame(of: window) else { return .noWindow }
        // 趁还在全屏先定好去哪块，退出全屏后窗口的位置不一定还在原来那块。
        let targetIndex = (displayIndex(containing: current, in: displays) + 1) % displays.count

        guard setFullScreen(false, window),
              // 必须明确答“不是全屏”才算。放动画时应用可能来不及回答，没回答不能当成已经退出。
              await wait(seconds: 3, until: { boolAttribute(window, "AXFullScreen") == false })
        else { return .refused }
        await waitUntilStill(window)

        let moved = await move(window, toDisplay: targetIndex, in: displays)
        // 没挪成也要恢复全屏，不能把窗口留在半路上。
        let restored = await enterFullScreen(window)
        guard moved else { return .refused }
        return restored ? .done : .fullScreenNotRestored
    }

    /// 挪到指定的显示器，并确认真的到了：有的应用会在退出全屏的最后一刻把自己放回原处，这时再挪一次。
    private static func move(
        _ window: AXUIElement, toDisplay index: Int, in displays: [DisplayArea]
    ) async -> Bool {
        for _ in 0..<3 {
            if let current = frame(of: window),
               case let source = displayIndex(containing: current, in: displays), source != index {
                let target = scaled(current, from: displays[source].visible, to: displays[index].visible)
                _ = apply(target.integral, to: window)
            }
            await waitUntilStill(window)
            if let now = frame(of: window), displayIndex(containing: now, in: displays) == index {
                return true
            }
        }
        return false
    }

    private static func enterFullScreen(_ window: AXUIElement) async -> Bool {
        for _ in 0..<3 {
            _ = setFullScreen(true, window)
            if await wait(seconds: 1.5, until: { isFullScreen(window) }) { return true }
        }
        return false
    }

    /// 等窗口的位置和大小连续 0.25 秒不变，最多等 2 秒。
    private static func waitUntilStill(_ window: AXUIElement) async {
        var last = frame(of: window)
        var stillCount = 0
        _ = await wait(seconds: 2) {
            let now = frame(of: window)
            stillCount = now != nil && now == last ? stillCount + 1 : 0
            last = now
            return stillCount > 5
        }
    }

    /// 每 0.05 秒看一次条件成立没有，成立返回 true，到时间还不成立返回 false。
    private static func wait(seconds: Double, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    private static func isFullScreen(_ window: AXUIElement) -> Bool {
        boolAttribute(window, "AXFullScreen") == true
    }

    /// 请求进入或退出全屏。返回 false 表示应用明确拒绝。
    /// 应用忙着放动画、没来得及回答时也返回 true，到底成没成由调用的地方等结果。
    private static func setFullScreen(_ on: Bool, _ window: AXUIElement) -> Bool {
        let result = AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, on as CFBoolean)
        return result == .success || result == .cannotComplete
    }

    // MARK: - 找窗口

    /// 当前最前面那个应用里，正在接收按键的窗口。
    private static func focusedWindow() -> AXUIElement? {
        var application: AXUIElement?

        // 先问系统"现在哪个应用在最前面"。
        let systemWide = AXUIElementCreateSystemWide()
        if let element = elementAttribute(systemWide, kAXFocusedApplicationAttribute) {
            application = element
        } else if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            // 个别情况下上面那一问得不到回答，退一步用另一个途径拿到最前面的应用。
            application = AXUIElementCreateApplication(pid)
        }
        guard let application else { return nil }

        // 有的应用不报告"接收按键的窗口"，就用它的"主窗口"。
        return elementAttribute(application, kAXFocusedWindowAttribute)
            ?? elementAttribute(application, kAXMainWindowAttribute)
    }

    // MARK: - 屏幕

    private struct DisplayArea {
        /// 整块屏幕（左上角为原点）。
        let full: CGRect
        /// 去掉菜单栏和程序坞之后能放窗口的区域（左上角为原点）。
        let visible: CGRect
    }

    private static func displayAreas() -> [DisplayArea] {
        // 主屏幕（带菜单栏的那块）永远排在第一个，它的高度是两种坐标互相换算的基准。
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        func flipped(_ rect: NSRect) -> CGRect {
            CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
        }
        return NSScreen.screens.map { screen in
            DisplayArea(full: flipped(screen.frame), visible: flipped(screen.visibleFrame))
        }
    }

    /// 窗口算在哪块屏幕上：和哪块屏幕重叠的面积最大就算哪块。完全不重叠时算主屏幕。
    private static func displayIndex(containing frame: CGRect, in displays: [DisplayArea]) -> Int {
        var best = 0
        var bestArea: CGFloat = 0
        for (index, display) in displays.enumerated() {
            let overlap = display.full.intersection(frame)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > bestArea {
                bestArea = area
                best = index
            }
        }
        return best
    }

    /// 把窗口从一块屏幕的可用区域"按比例"搬到另一块：
    /// 原来离左边四分之一、占一半宽，搬过去还是离左边四分之一、占一半宽。最后保证不超出新屏幕的可用区域。
    private static func scaled(_ frame: CGRect, from source: CGRect, to destination: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0 else { return destination }
        let width = min(frame.width / source.width * destination.width, destination.width)
        let height = min(frame.height / source.height * destination.height, destination.height)
        var x = destination.minX + (frame.minX - source.minX) / source.width * destination.width
        var y = destination.minY + (frame.minY - source.minY) / source.height * destination.height
        x = min(max(x, destination.minX), destination.maxX - width)
        y = min(max(y, destination.minY), destination.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    // MARK: - 读写窗口的位置和大小

    private static func frame(of window: AXUIElement) -> CGRect? {
        guard let positionValue = valueAttribute(window, kAXPositionAttribute),
              let sizeValue = valueAttribute(window, kAXSizeAttribute)
        else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &position),
              AXValueGetValue(sizeValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: position, size: size)
    }

    /// 把窗口摆到指定位置。返回位置有没有设成功。
    ///
    /// 顺序是"先设大小、再设位置、再设一次大小"：
    /// 窗口在屏幕边缘时，系统可能不让它一下子变得比当前屏幕剩余空间还大，所以先缩放再挪；
    /// 挪到位之后有些应用会自己再调一次大小，所以最后补设一次。
    private static func apply(_ target: CGRect, to window: AXUIElement) -> Bool {
        var size = target.size
        var position = target.origin
        guard let sizeValue = AXValueCreate(.cgSize, &size),
              let positionValue = AXValueCreate(.cgPoint, &position)
        else { return false }

        // 有的窗口大小是固定的（例如系统设置），设大小会失败，但仍然可以挪位置，所以大小的结果不当作失败。
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        let moved = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, positionValue)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        return moved == .success
    }

    // MARK: - 向辅助功能接口取值的小工具

    private static func copyAttribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value
    }

    private static func elementAttribute(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copyAttribute(element, attribute),
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    private static func valueAttribute(_ element: AXUIElement, _ attribute: String) -> AXValue? {
        guard let value = copyAttribute(element, attribute),
              CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        return (value as! AXValue)
    }

    private static func boolAttribute(_ element: AXUIElement, _ attribute: String) -> Bool? {
        copyAttribute(element, attribute) as? Bool
    }
}
