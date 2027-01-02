import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// 取出用户在别的应用里选中的文字，以及把一段文字写回去替换掉选中的部分。
/// 两件事都需要"辅助功能"授权。
@MainActor
enum SelectedText {
    struct Selection {
        let text: String
        /// 选中的文字在屏幕上的位置（屏幕坐标，原点在主屏幕左下角）。问不到时为 nil。
        let bounds: NSRect?
    }

    /// 取出当前选中的文字。没有选中、或没有授权时返回 nil。
    ///
    /// 先直接向当前应用询问"你选中了什么"。很多应用不回答这个问题，
    /// 这时退一步：替用户按一下 ⌘C，从剪贴板里读出来，再把剪贴板恢复原样。
    /// 这一步不能省：2027-01-01 去掉过，结果在这些应用里选中了也翻译不了。
    ///
    /// - Parameter onLate: 已经返回 nil 之后，反应慢的应用才把选中的文字交出来时调用。
    static func read(onLate: @escaping (Selection) -> Void) async -> Selection? {
        stopWaiting()
        guard AXIsProcessTrusted() else { return nil }
        AccessibilityTimeout.applyOnce()

        // 日志只记用了多久，不记内容，用来查哪一步慢。
        let start = ContinuousClock.now
        if let selection = readViaAccessibility() {
            Log.info("取选中文字：直接问到，用了 \(ContinuousClock.now - start)")
            return selection
        }
        let asked = ContinuousClock.now - start
        let text = await readViaCopy(onLate: onLate)
        Log.info("取选中文字：\(text == nil ? "没取到" : "靠 ⌘C")，询问 \(asked)，总共 \(ContinuousClock.now - start)")
        return text.map { Selection(text: $0, bounds: nil) }
    }

    /// 用一段文字替换掉当前选中的部分：把文字放进剪贴板，替用户按 ⌘V，再把剪贴板恢复原样。
    /// 调用前要保证原来的应用仍然在接收按键（Penknife 自己的小窗口要先关掉）。
    static func replace(with text: String) async {
        guard AXIsProcessTrusted() else { return }
        stopWaiting()
        let pasteboard = NSPasteboard.general
        PasteboardGuard.willBorrow()
        let before = pasteboard.changeCount
        let saved = PasteboardSnapshot(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: PasteboardGuard.transientType)
        PasteboardGuard.ignore(changeCount: pasteboard.changeCount)

        await KeySender.press(combo(kVK_ANSI_V))
        Log.info("替换原文：已替用户按 ⌘V，前台应用 \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "未知")")
        // 等对方应用把内容贴完，再恢复剪贴板。
        try? await Task.sleep(for: .milliseconds(350))
        giveBack(saved, to: pasteboard, before: before)
    }

    // MARK: - 直接询问

    private static func readViaAccessibility() -> Selection? {
        let systemWide = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            systemWide, kAXFocusedUIElementAttribute as CFString, &focused
        ) == .success,
            let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return nil }
        let element = focused as! AXUIElement

        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element, kAXSelectedTextAttribute as CFString, &value
        ) == .success,
            let text = value as? String,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }

        return Selection(text: text, bounds: selectionBounds(of: element))
    }

    /// 选中的那段文字在屏幕上占哪一块。很多应用不支持，问不到就返回 nil。
    private static func selectionBounds(of element: AXUIElement) -> NSRect? {
        var range: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element, kAXSelectedTextRangeAttribute as CFString, &range
        ) == .success, let range else { return nil }

        var boundsValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXBoundsForRangeParameterizedAttribute as CFString, range, &boundsValue
        ) == .success,
            let boundsValue, CFGetTypeID(boundsValue) == AXValueGetTypeID()
        else { return nil }

        var rect = CGRect.zero
        guard AXValueGetValue(boundsValue as! AXValue, .cgRect, &rect),
              rect.width > 0, rect.height > 0
        else { return nil }
        // 辅助功能接口的坐标原点在主屏幕左上角、向下为正，这里换成界面框架用的左下角、向上为正。
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: - 退一步：替用户按 ⌘C

    /// 按完 ⌘C 先等这么久。大多数应用几十毫秒就好，等久了，没选中时弹窗会出得很慢。
    private static let shortWait = 12
    /// 短等之后还在后台接着等这么久，专门照顾反应慢的应用。
    private static let longWait = 50
    /// 正在后台接着等的那一次。
    private static var lateCopy: Task<Void, Never>?

    private static func readViaCopy(onLate: @escaping (Selection) -> Void) async -> String? {
        let pasteboard = NSPasteboard.general
        // 先等用户松开快捷键，再备份剪贴板。反过来的话，用户刚按的 ⌘C 可能在等的时候才生效，
        // 会被当成选中的文字，恢复时又被更早的内容盖掉。
        await KeySender.waitForModifiers()
        PasteboardGuard.willBorrow()
        let before = pasteboard.changeCount
        let saved = PasteboardSnapshot(pasteboard)
        let app = NSWorkspace.shared.frontmostApplication?.processIdentifier

        await KeySender.press(combo(kVK_ANSI_C))

        if await waitForChange(of: pasteboard, from: before, times: shortWait) {
            return takeCopied(from: pasteboard, before: before, saved: saved)
        }
        // 多半是没选中，先让调用方往下走。万一只是应用反应慢，晚到的内容也要接住：
        // 剪贴板照样恢复，再把选中的文字交出去。
        lateCopy = Task {
            guard await waitForChange(of: pasteboard, from: before, times: longWait),
                  !Task.isCancelled,
                  // 用户已经换到别的应用，这次变化多半是他自己复制的，不动它。
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == app
            else { return }
            if let text = takeCopied(from: pasteboard, before: before, saved: saved) {
                onLate(Selection(text: text, bounds: nil))
            }
        }
        return nil
    }

    /// 不再等晚到的 ⌘C。Penknife 自己要改剪贴板之前调用，免得把自己放进去的内容当成晚到的。
    static func stopWaiting() {
        lateCopy?.cancel()
        lateCopy = nil
    }

    /// 每 20 毫秒看一次剪贴板变了没有，最多看 times 次。
    private static func waitForChange(of pasteboard: NSPasteboard, from before: Int, times: Int) async -> Bool {
        for _ in 0..<times {
            try? await Task.sleep(for: .milliseconds(20))
            if Task.isCancelled { return false }
            if pasteboard.changeCount != before { return true }
        }
        return false
    }

    private static func takeCopied(
        from pasteboard: NSPasteboard, before: Int, saved: PasteboardSnapshot
    ) -> String? {
        PasteboardGuard.ignore(changeCount: pasteboard.changeCount)
        let text = PasteboardContent.selectedText(copiedTo: pasteboard)
        giveBack(saved, to: pasteboard, before: before)
        return text
    }

    /// 把借用的剪贴板恢复原样，并声明这几次变化都不是用户复制的。
    private static func giveBack(_ saved: PasteboardSnapshot, to pasteboard: NSPasteboard, before: Int) {
        saved.restore(to: pasteboard)
        PasteboardGuard.ignore(changeCount: pasteboard.changeCount)
        AIAnswers.shared.ignoreClipboardChange(from: before, to: pasteboard.changeCount)
    }

    private static func combo(_ keyCode: Int) -> KeyCombo {
        KeyCombo(keyCode: UInt32(keyCode), modifiers: UInt32(cmdKey))
    }
}
