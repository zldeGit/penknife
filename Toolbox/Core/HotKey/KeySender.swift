import AppKit

/// 替用户按键：向系统发出和真实键盘一样的按键事件。
///
/// 这件事需要用户在"系统设置 › 隐私与安全性 › 辅助功能"里给 Penknife 授权，没授权时系统会直接丢掉这些按键。
/// 替用户粘贴、取选中的文字时用到它；用快捷键打开应用不需要这个授权。
@MainActor
enum KeySender {
    /// 用户是否已经授权。
    static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// 让系统弹出授权提示（提示里有"打开系统设置"按钮）。已经授权时什么都不发生。
    static func promptForTrust() {
        // 键名是系统常量 kAXTrustedCheckOptionPrompt 的值。
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    static func openScreenRecordingSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    /// 按一次这组键。
    static func press(_ combo: KeyCombo) async {
        await waitForModifiers()
        post(combo)
    }

    /// 用户是按着自己的快捷键触发到这里的，手可能还没松开。
    /// 等修饰键都松开再发，免得和要发的键叠在一起变成另一组键。最多等 1 秒。
    static func waitForModifiers() async {
        for _ in 0..<50 where physicalModifiersDown {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// 等这几个键都松开，最多等 2 秒。返回 false 表示一直没松开。
    static func waitForRelease(of keyCodes: [Int]) async -> Bool {
        for _ in 0..<100 {
            let isDown = keyCodes.contains { CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0)) }
            if !isDown { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private static var physicalModifiersDown: Bool {
        let flags = CGEventSource.flagsState(.hidSystemState)
        return !flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
    }

    private static func post(_ combo: KeyCombo) {
        guard !combo.isGesture else { return }
        // 用独立的事件源，并明确写出修饰键，不受键盘当前状态影响。
        let source = CGEventSource(stateID: .privateState)
        let keyCode = CGKeyCode(combo.keyCode)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: keyDown)
            event?.flags = combo.cgFlags
            event?.post(tap: .cghidEventTap)
        }
    }

    private static func open(_ urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}
