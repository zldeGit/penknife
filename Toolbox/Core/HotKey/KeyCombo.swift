import AppKit
import Carbon.HIToolbox
import IOKit.hidsystem

enum ModifierSide: String, Codable, CaseIterable, Sendable {
    case any, left, right

    var title: String {
        switch self {
        case .any: String(localized: "不限")
        case .left: String(localized: "仅左")
        case .right: String(localized: "仅右")
        }
    }
}

enum ShortcutModifier: String, CaseIterable, Sendable {
    case control, option, shift, command

    var symbol: String {
        switch self {
        case .control: "⌃"
        case .option: "⌥"
        case .shift: "⇧"
        case .command: "⌘"
        }
    }

    var title: String { symbol + " " + (self == .control ? "Ctrl" : rawValue.capitalized) }

    fileprivate var carbonBit: UInt32 {
        switch self {
        case .control: UInt32(controlKey)
        case .option: UInt32(optionKey)
        case .shift: UInt32(shiftKey)
        case .command: UInt32(cmdKey)
        }
    }

    private var bits: (left: Int32, right: Int32) {
        switch self {
        case .control: (NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK)
        case .option: (NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK)
        case .shift: (NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK)
        case .command: (NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK)
        }
    }

    // 读取主键按下那一刻的设备标志。仅有通用标志或两边同时按下时，不猜测位置。
    fileprivate func matches(_ side: ModifierSide, flags: CGEventFlags) -> Bool {
        guard side != .any else { return true }
        let mask = UInt64(bits.left | bits.right)
        return flags.rawValue & mask == UInt64(side == .left ? bits.left : bits.right)
    }

    /// 手势没有对应的键盘事件。只在三指到齐时，为缺少左右信息的修饰键补读键位。
    static func gestureFlags(_ flags: CGEventFlags, isDown: (CGKeyCode) -> Bool) -> CGEventFlags {
        var raw = flags.rawValue
        let modifiers = KeyCombo.carbonModifiers(from: flags)
        for modifier in allCases where modifiers & modifier.carbonBit != 0 {
            let bits = modifier.bits
            guard raw & UInt64(bits.left | bits.right) == 0 else { continue }
            let codes: (Int, Int) = switch modifier {
            case .control: (kVK_Control, kVK_RightControl)
            case .option: (kVK_Option, kVK_RightOption)
            case .shift: (kVK_Shift, kVK_RightShift)
            case .command: (kVK_Command, kVK_RightCommand)
            }
            if isDown(CGKeyCode(codes.0)) { raw |= UInt64(bits.left) }
            if isDown(CGKeyCode(codes.1)) { raw |= UInt64(bits.right) }
        }
        return CGEventFlags(rawValue: raw)
    }
}

/// 触控板手势触发类型。
enum TrackpadGesture: String, Codable, Hashable, Sendable {
    case threeFingerTap
}

/// 一组快捷键：一个按键加若干修饰键（⌘ ⌥ ⌃ ⇧），也可以是配合修饰键的鼠标按键或触控板手势。
/// 修饰键按系统热键接口（Carbon）要求的位来存，注册时可以直接用。
struct KeyCombo: Codable, Hashable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32
    var gesture: TrackpadGesture?
    // 不限左右时省略整个字段，旧的单项和 alternatives 都不需要迁移。
    private var sides: [String: ModifierSide]?

    init(keyCode: UInt32, modifiers: UInt32, gesture: TrackpadGesture? = nil) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.gesture = gesture
    }

    /// 触控板三指轻点（可配合修饰键）。
    static func threeFingerTap(modifiers: UInt32 = 0) -> KeyCombo {
        KeyCombo(keyCode: 0, modifiers: modifiers, gesture: .threeFingerTap)
    }

    /// 鼠标按键也存在 keyCode 里，从这个数往上排，不会和键盘的编号（最大 127）混淆。
    private static let mouseKeyBase: UInt32 = 0x1000

    /// 鼠标按键（可配合修饰键）。编号按系统的来：2 是中键，3 是后退，4 是前进。
    /// 左键和右键不能当快捷键，否则就没法点东西了，返回 nil。
    static func mouse(button: Int, modifiers: UInt32 = 0) -> KeyCombo? {
        guard (2...31).contains(button) else { return nil }
        return KeyCombo(keyCode: mouseKeyBase + UInt32(button), modifiers: modifiers)
    }

    /// 是鼠标按键时返回它的编号。
    var mouseButton: Int? {
        gesture == nil && keyCode >= Self.mouseKeyBase ? Int(keyCode - Self.mouseKeyBase) : nil
    }

    /// 系统的热键接口认不出左右修饰键，也不收鼠标按键，这两类要靠事件过滤器，需要“辅助功能”授权。
    var needsEventTap: Bool {
        !isGesture && (hasSideRestrictions || mouseButton != nil)
    }

    /// 是否为触控板手势（而非键盘按键）。
    var isGesture: Bool {
        gesture != nil
    }

    var activeModifiers: [ShortcutModifier] {
        ShortcutModifier.allCases.filter { modifiers & $0.carbonBit != 0 }
    }

    var hasSideRestrictions: Bool {
        sides != nil && activeModifiers.contains { side(for: $0) != .any }
    }

    func side(for modifier: ShortcutModifier) -> ModifierSide {
        sides?[modifier.rawValue] ?? .any
    }

    func withSide(_ side: ModifierSide, for modifier: ShortcutModifier) -> KeyCombo {
        guard modifiers & modifier.carbonBit != 0 else { return self }
        var result = self
        var updated = sides ?? [:]
        updated[modifier.rawValue] = side == .any ? nil : side
        result.sides = updated.isEmpty ? nil : updated
        return result
    }

    /// 只要存在一种按法能同时触发两项，就不能同时登记。例如「左 ⌘ + ⇧」和「⌘ + 右 ⇧」。
    func overlaps(_ other: KeyCombo) -> Bool {
        guard keyCode == other.keyCode, gesture == other.gesture, modifiers == other.modifiers else {
            return false
        }
        return activeModifiers.allSatisfy {
            let a = side(for: $0), b = other.side(for: $0)
            return a == .any || b == .any || a == b
        }
    }

    func matchesModifiers(_ flags: CGEventFlags) -> Bool {
        guard modifiers == Self.carbonModifiers(from: flags) else { return false }
        guard sides != nil else { return true }
        return activeModifiers.allSatisfy { $0.matches(side(for: $0), flags: flags) }
    }

    /// 从一次键盘或鼠标按键事件生成。不满足"能当全局快捷键"的条件时返回 nil。
    init?(event: NSEvent) {
        if event.type == .otherMouseDown {
            let modifiers = Self.carbonModifiers(from: event.modifierFlags)
            guard let combo = Self.mouse(button: event.buttonNumber, modifiers: modifiers) else { return nil }
            self = combo
            return
        }
        let keyCode = UInt32(event.keyCode)
        let modifiers = Self.carbonModifiers(from: event.modifierFlags)
        let combo = KeyCombo(keyCode: keyCode, modifiers: modifiers)
        guard combo.isValid else { return nil }
        self = combo
    }

    /// 触控板手势、鼠标中键和侧键可单独使用；键盘按键必须带 ⌘、⌥、⌃ 之一，或为 F1–F20。
    /// 否则像单按一个字母这样的组合会让这个键在所有应用里都打不出字。
    var isValid: Bool {
        if gesture != nil || mouseButton != nil { return true }
        let strong = UInt32(cmdKey | optionKey | controlKey)
        if modifiers & strong != 0 { return true }
        return Self.functionKeyCodes.contains(Int(keyCode))
    }

    /// 界面上显示的样子，例如 "⌃⌥⌘C" 或 "⌘三指轻点"。
    var displayString: String {
        var text = ""
        for modifier in activeModifiers {
            switch side(for: modifier) {
            case .left: text += String(localized: "左")
            case .right: text += String(localized: "右")
            case .any: break
            }
            text += modifier.symbol
        }
        if gesture == .threeFingerTap {
            return text.isEmpty ? String(localized: "三指轻点") : String(localized: "\(text)三指轻点")
        }
        if let mouseButton {
            return text + Self.mouseButtonName(mouseButton)
        }
        return text + (Self.keyNames[Int(keyCode)] ?? String(localized: "键\(Int(keyCode))"))
    }

    private static func mouseButtonName(_ button: Int) -> String {
        switch button {
        case 2: String(localized: "鼠标中键")
        case 3: String(localized: "鼠标后退键")
        case 4: String(localized: "鼠标前进键")
        // 系统从 0 数起，鼠标说明书一般从 1 数起。
        default: String(localized: "鼠标键 \(button + 1)")
        }
    }

    /// 模拟按键时用的修饰键标志。
    var cgFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.maskShift) }
        return flags
    }

    /// 界面框架（Cocoa）的修饰键标志和系统热键接口（Carbon）的不是同一套数值，这里做换算。
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result = 0
        if flags.contains(.command) { result |= cmdKey }
        if flags.contains(.option) { result |= optionKey }
        if flags.contains(.control) { result |= controlKey }
        if flags.contains(.shift) { result |= shiftKey }
        return UInt32(result)
    }

    /// CGEvent 的修饰键标志换算为 Carbon 位。
    static func carbonModifiers(from flags: CGEventFlags) -> UInt32 {
        var result = 0
        if flags.contains(.maskCommand) { result |= cmdKey }
        if flags.contains(.maskAlternate) { result |= optionKey }
        if flags.contains(.maskControl) { result |= controlKey }
        if flags.contains(.maskShift) { result |= shiftKey }
        return UInt32(result)
    }

    private static let functionKeyCodes: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ]

    /// 按键编号到显示名称的对照表（按美式键盘布局）。
    private static let keyNames: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E",
        kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J",
        kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O",
        kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
        kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y",
        kVK_ANSI_Z: "Z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
        kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[",
        kVK_ANSI_RightBracket: "]", kVK_ANSI_Backslash: "\\", kVK_ANSI_Semicolon: ";",
        kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
        kVK_ANSI_Grave: "`",
        kVK_Space: String(localized: "空格"), kVK_Return: "↩", kVK_Tab: "⇥", kVK_Escape: "⎋",
        kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]
}
