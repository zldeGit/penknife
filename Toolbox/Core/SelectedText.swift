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
    /// 先直接向当前应用询问"你选中了什么"。有些应用不回答这个问题，
    /// 这时退一步：替用户按一下 ⌘C，从剪贴板里读出来，再把剪贴板恢复原样。
    static func read() async -> Selection? {
        guard AXIsProcessTrusted() else { return nil }
        AccessibilityTimeout.applyOnce()

        if let selection = readViaAccessibility() {
            return selection
        }
        if let text = await readViaCopy() {
            return Selection(text: text, bounds: nil)
        }
        return nil
    }

    /// 用一段文字替换掉当前选中的部分：把文字放进剪贴板，替用户按 ⌘V，再把剪贴板恢复原样。
    /// 调用前要保证原来的应用仍然在接收按键（Penknife 自己的小窗口要先关掉）。
    static func replace(with text: String) async {
        guard AXIsProcessTrusted() else { return }
        let pasteboard = NSPasteboard.general
        let saved = snapshot(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: PasteboardGuard.transientType)
        PasteboardGuard.ignore(changeCount: pasteboard.changeCount)

        await KeySender.press([combo(kVK_ANSI_V)], gap: .zero)
        // 等对方应用把内容贴完，再恢复剪贴板。
        try? await Task.sleep(for: .milliseconds(350))
        restore(saved, to: pasteboard)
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

    private static func readViaCopy() async -> String? {
        let pasteboard = NSPasteboard.general
        let saved = snapshot(pasteboard)
        let before = pasteboard.changeCount

        await KeySender.press([combo(kVK_ANSI_C)], gap: .zero)

        // 等对方应用把内容放进剪贴板，最多等 0.4 秒。
        var copied: String?
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(20))
            if pasteboard.changeCount != before {
                PasteboardGuard.ignore(changeCount: pasteboard.changeCount)
                copied = pasteboard.string(forType: .string)
                break
            }
        }
        // 剪贴板变过才需要恢复；没变说明什么都没选中，不去动它。
        if pasteboard.changeCount != before {
            restore(saved, to: pasteboard)
        }
        guard let copied, !copied.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return copied
    }

    private static func combo(_ keyCode: Int) -> KeyCombo {
        KeyCombo(keyCode: UInt32(keyCode), modifiers: UInt32(cmdKey))
    }

    // MARK: - 保存和恢复剪贴板

    /// 把剪贴板现在的内容原样记下来（每一项的每一种格式）。
    private static func snapshot(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            var contents: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                contents[type] = item.data(forType: type)
            }
            return contents
        }
    }

    private static func restore(
        _ saved: [[NSPasteboard.PasteboardType: Data]], to pasteboard: NSPasteboard
    ) {
        pasteboard.clearContents()
        let items = saved.map { contents in
            let item = NSPasteboardItem()
            for (type, data) in contents {
                item.setData(data, forType: type)
            }
            return item
        }
        if !items.isEmpty {
            pasteboard.writeObjects(items)
        }
        PasteboardGuard.ignore(changeCount: pasteboard.changeCount)
    }
}
