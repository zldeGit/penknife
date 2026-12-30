import AppKit

/// 替用户按键：向系统发出和真实键盘一样的按键事件。
///
/// 这件事需要用户在"系统设置 › 隐私与安全性 › 辅助功能"里给 Penknife 授权，没授权时系统会直接丢掉这些按键。
/// 只有"系统功能"类的条目用到它；用快捷键打开应用不需要这个授权。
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

    static func openKeyboardSettings() {
        open("x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
    }

    /// 依次按下几组键，每组之间停一小会儿，等上一组键呼出的界面出现。
    static func press(_ steps: [KeyCombo], gap: Duration) async {
        // 用户是按着自己的快捷键触发到这里的，手可能还没松开。
        // 等修饰键都松开再发，免得和要发的键叠在一起变成另一组键。最多等 1 秒。
        for _ in 0..<50 where physicalModifiersDown {
            try? await Task.sleep(for: .milliseconds(20))
        }

        for (index, step) in steps.enumerated() {
            if index > 0 {
                try? await Task.sleep(for: gap)
            }
            post(step)
        }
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

/// 读取系统自己的快捷键设置（"系统设置 › 键盘 › 键盘快捷键"里的那些）。
enum SystemShortcuts {
    /// "显示聚焦搜索"现在设的快捷键。用户把它关掉了就返回 nil。
    static var showSpotlight: KeyCombo? {
        let domain = "com.apple.symbolichotkeys" as CFString
        CFPreferencesAppSynchronize(domain)
        let table = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? [String: Any]

        // 64 是"显示聚焦搜索"在系统快捷键表里的编号。表里没有这一项说明用户从没改过，系统默认是 ⌘空格。
        guard let item = table?["64"] as? [String: Any] else {
            return KeyCombo(keyCode: 49, modifiers: KeyCombo.carbonModifiers(from: .command))
        }
        guard (item["enabled"] as? Bool) == true,
              let value = item["value"] as? [String: Any],
              let parameters = value["parameters"] as? [Int],
              parameters.count >= 3,
              parameters[1] != 65535
        else { return nil }

        // 三个数依次是：字符、按键编号、修饰键。
        let flags = NSEvent.ModifierFlags(rawValue: UInt(parameters[2]))
        return KeyCombo(keyCode: UInt32(parameters[1]), modifiers: KeyCombo.carbonModifiers(from: flags))
    }
}
