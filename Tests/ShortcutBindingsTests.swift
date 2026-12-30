import Carbon.HIToolbox
import CoreGraphics
import Foundation
import IOKit.hidsystem

// swiftc -swift-version 6 Toolbox/Core/HotKey/{KeyCombo,ShortcutBindings}.swift Tests/ShortcutBindingsTests.swift -o build/ShortcutBindingsTests && build/ShortcutBindingsTests
@main
struct ShortcutBindingsTests {
    static func main() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let gesture = KeyCombo.threeFingerTap()
        let modifiedGesture = KeyCombo.threeFingerTap(modifiers: UInt32(cmdKey))
        let key = KeyCombo(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(cmdKey | optionKey))
        let second = KeyCombo(keyCode: UInt32(kVK_F18), modifiers: 0)

        for original in [gesture, modifiedGesture, key] {
            let oldData = try encoder.encode(original)
            let restored = try decoder.decode(ShortcutBindings.self, from: oldData)
            precondition(restored.values == [original])
            let single = try JSONSerialization.jsonObject(with: encoder.encode(restored)) as! NSDictionary
            let old = try JSONSerialization.jsonObject(with: oldData) as! NSDictionary
            precondition(single == old)
        }
        let initial = ShortcutBindings([gesture])!
        let pair = initial.replacing(nil, with: key)!
        let multi = pair.replacing(nil, with: second)!
        precondition(multi.values == [gesture, key, second])
        precondition(multi.replacing(nil, with: key) == multi)
        precondition(multi.replacing(gesture, with: key) == multi)
        precondition(multi.replacing(key, with: modifiedGesture)?.values == [gesture, modifiedGesture, second])
        precondition(multi.replacing(gesture, with: nil)?.values == [key, second])
        precondition(pair.replacing(key, with: nil) == initial)
        precondition(initial.replacing(gesture, with: nil) == nil)
        precondition(ShortcutBindings([key, gesture, key])?.values == [key, gesture])
        let saved = try encoder.encode(multi)
        let first = try decoder.decode(KeyCombo.self, from: saved)
        let restored = try decoder.decode(ShortcutBindings.self, from: saved)
        precondition(first == gesture && restored == multi)
        let actions = ["left": multi, "right": initial]
        let loaded = try decoder.decode([String: ShortcutBindings].self, from: encoder.encode(actions))
        precondition(actions == loaded)
        testModifierSides()
        testCombinedModifiers()
        try testSavedSides()
        print("ShortcutBindingsTests passed")
    }

    static func testModifierSides() {
        // 用系统定义的事件位构造输入，避免实现和测试一起把左右或不同修饰键弄反。
        let cases: [(ShortcutModifier, Int, CGEventFlags, Int32, Int32)] = [
            (.command, cmdKey, .maskCommand, NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK),
            (.control, controlKey, .maskControl, NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK),
            (.option, optionKey, .maskAlternate, NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK),
            (.shift, shiftKey, .maskShift, NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK),
        ]
        for (modifier, carbon, flags, leftMask, rightMask) in cases {
            let any = KeyCombo(keyCode: UInt32(kVK_F18), modifiers: UInt32(carbon))
            let left = any.withSide(.left, for: modifier)
            let right = any.withSide(.right, for: modifier)
            precondition(any.activeModifiers == [modifier] && any.side(for: modifier) == .any)
            precondition(left.hasSideRestrictions && right.hasSideRestrictions && !any.hasSideRestrictions)
            precondition(left.displayString != right.displayString && left.displayString != any.displayString)
            precondition(left.withSide(.any, for: modifier) == any)
            precondition(left.withSide(.right, for: modifier) == right)
            precondition(any.overlaps(left) && right.overlaps(any) && left.overlaps(left))
            precondition(!left.overlaps(right) && !right.overlaps(left))

            // 限定单侧时，两侧同时按下或来源没给出左右信息都不触发。
            for bits in [0, leftMask, rightMask, leftMask | rightMask] {
                let event = CGEventFlags(rawValue: flags.rawValue | UInt64(bits))
                precondition(any.matchesModifiers(event))
                precondition(left.matchesModifiers(event) == (bits == leftMask))
                precondition(right.matchesModifiers(event) == (bits == rightMask))
            }
        }
    }

    static func testCombinedModifiers() {
        let key = KeyCombo(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(cmdKey | shiftKey))
        let rightCommand = key.withSide(.right, for: .command)
        let leftShift = key.withSide(.left, for: .shift)
        let both = rightCommand.withSide(.left, for: .shift)
        precondition(rightCommand.overlaps(leftShift) && leftShift.overlaps(rightCommand))
        precondition(both.overlaps(rightCommand) && both.overlaps(leftShift))
        precondition(!both.overlaps(key.withSide(.right, for: .shift)))
        precondition(!both.overlaps(KeyCombo(keyCode: key.keyCode, modifiers: UInt32(cmdKey))))
        precondition(!both.overlaps(KeyCombo(keyCode: UInt32(kVK_ANSI_J), modifiers: key.modifiers)))
        for shift in [NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK] {
            let device = CGEventFlags(rawValue: UInt64(NX_DEVICERCMDKEYMASK | shift))
            let event: CGEventFlags = [.maskCommand, .maskShift, device]
            precondition(rightCommand.matchesModifiers(event))
            precondition(both.matchesModifiers(event) == (shift == NX_DEVICELSHIFTKEYMASK))
            precondition(!rightCommand.matchesModifiers(event.union(.maskControl)))
            precondition(!rightCommand.matchesModifiers(event.subtracting(.maskShift)))
        }
    }

    static func testSavedSides() throws {
        // 固定旧版 JSON，避免用新编码器构造历史配置，漏掉多写字段或解码不兼容。
        let legacy = Data("""
        {"keyCode":0,"modifiers":256,"alternatives":[{"keyCode":0,"modifiers":256,"gesture":"threeFingerTap"}]}
        """.utf8)
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let original = try decoder.decode(ShortcutBindings.self, from: legacy)
        let key = KeyCombo(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(cmdKey))
        let tap = KeyCombo.threeFingerTap(modifiers: UInt32(cmdKey))
        precondition(original.values == [key, tap] && !key.overlaps(tap))
        let old = try JSONSerialization.jsonObject(with: legacy) as! NSDictionary
        let encoded = try JSONSerialization.jsonObject(with: encoder.encode(original)) as! NSDictionary
        precondition(old == encoded)

        let left = key.withSide(.left, for: .command)
        let right = key.withSide(.right, for: .command)
        let rightTap = tap.withSide(.right, for: .command)
        let leftTap = tap.withSide(.left, for: .command)
        let changed = ShortcutBindings([left, right, rightTap, leftTap, right])!
        let restored = try decoder.decode(ShortcutBindings.self, from: encoder.encode(changed))
        precondition(restored.values == [left, right, rightTap, leftTap])
        precondition(restored.replacing(left, with: nil)?.values == [right, rightTap, leftTap])
        precondition(!right.overlaps(rightTap) && !rightTap.overlaps(leftTap) && tap.overlaps(leftTap))
        let flags: CGEventFlags = [.maskCommand, CGEventFlags(rawValue: UInt64(NX_DEVICERCMDKEYMASK))]
        precondition(restored.values.filter { $0.matchesModifiers(flags) } == [right, rightTap])
    }
}
