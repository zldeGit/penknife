import Foundation

// swiftc -swift-version 6 Toolbox/Core/HotKey/KeyCombo.swift Toolbox/Tools/InputDevices/KeyboardSwapRules.swift Tests/KeyboardSwapRulesTests.swift -o build/KeyboardSwapRulesTests && build/KeyboardSwapRulesTests
@main
struct KeyboardSwapRulesTests {
    static func main() throws {
        func keyboard(_ location: Int, serial: String? = nil, physicalID: String? = nil,
                      builtIn: Bool = false, product: Int = 2) -> KeyboardDevice {
            KeyboardDevice(name: "Keyboard", isBuiltIn: builtIn, vendorID: 1, productID: product,
                           serial: serial, physicalID: physicalID, transport: "USB", location: location)
        }
        let a = keyboard(1, serial: "one")
        let b = keyboard(2, serial: "two")
        let builtIn = keyboard(0, builtIn: true)
        let later = keyboard(3, product: 3)
        precondition(KeyboardDevice.list([a, b, a, builtIn, a]) == [builtIn, a, b])
        precondition(keyboard(1).id != keyboard(2).id)
        precondition(keyboard(1, serial: "0000").id == keyboard(1).id)
        precondition(keyboard(1, physicalID: "BT").id == keyboard(2, physicalID: "BT").id)

        let old = """
        {"isEnabled":true,"swapsBuiltIn":true,"externalModels":[
          {"vendorID":1,"productID":2},{"vendorID":1,"productID":3}]}
        """
        let decoder = JSONDecoder()
        var disabled = try decoder.decode(KeyboardSwapRules.self, from: Data(
            old.replacingOccurrences(of: "\"isEnabled\":true", with: "\"isEnabled\":false").utf8
        ))
        precondition(!disabled.resolveLegacyModels([a, builtIn]))
        for device in [a, builtIn] { precondition(disabled.mapping(for: device, in: "com.microsoft.rdc.macos") == nil) }
        var rules = try decoder.decode(KeyboardSwapRules.self, from: Data(old.utf8))
        precondition(rules.resolveLegacyModels([a, b, builtIn]))
        precondition(rules[a] && rules[b] && rules[builtIn])
        precondition(!rules[keyboard(4, serial: "new")])
        rules[b] = false
        precondition(!rules.resolveLegacyModels([]))
        let saved = try JSONEncoder().encode(rules)
        precondition(!String(decoding: saved, as: UTF8.self).contains("isEnabled"))
        var reconnected = try decoder.decode(KeyboardSwapRules.self, from: saved)
        precondition(reconnected.resolveLegacyModels([b, later, builtIn, a]))
        precondition(reconnected[later] && reconnected[keyboard(9, serial: "one")] && !reconnected[b])

        // 旧版的设置搬过来：清单里自动有 Windows App 一行，用起来和以前一样。
        let rdc = "com.microsoft.rdc.macos"
        let swap = ModifierMapping.swapping(.option, .command)
        precondition(reconnected.apps.map(\.appID) == [rdc] && reconnected.apps[0].kind == .optionCommand)
        for app in [nil, "com.apple.finder", rdc, "com.apple.finder"] {
            for device in [builtIn, a, later] {
                precondition(reconnected.mapping(for: device, in: app) == (app == rdc ? swap : nil))
            }
            precondition(reconnected.mapping(for: b, in: app) == nil)
        }
        // 2026-12 的版本只存了 choices。没单独设过的键盘保持不生效。
        let recent = try decoder.decode(KeyboardSwapRules.self, from: Data(#"{"choices":{"built-in":true}}"#.utf8))
        precondition(recent.mapping(for: builtIn, in: rdc) == swap && recent.mapping(for: a, in: rdc) == nil)
        // 从没打开过的按新用户处理：清单是空的，加了应用后所有键盘马上生效。
        for empty in [#"{"choices":{"built-in":false}}"#, #"{"choices":{}}"#, "{}"] {
            var fresh = try decoder.decode(KeyboardSwapRules.self, from: Data(empty.utf8))
            precondition(fresh.apps.isEmpty && fresh.mapping(for: builtIn, in: rdc) == nil)
            fresh.add(AppModifierRule(appID: "vm", name: "VM", kind: .controlCommand))
            precondition(fresh.mapping(for: a, in: "vm") == .swapping(.control, .command))
        }
        precondition(disabled.apps.isEmpty)

        checkMapping()
        try checkApps()
        print("KeyboardSwapRulesTests passed")
    }

    static func checkMapping() {
        // 系统改键表：左右分别换，和旧版写的完全一样。
        let table = ModifierMapping.swapping(.option, .command).table.map { [$0.source, $0.target] }
        precondition(Set(table) == [
            [0x7_0000_00E2, 0x7_0000_00E3], [0x7_0000_00E3, 0x7_0000_00E2],
            [0x7_0000_00E6, 0x7_0000_00E7], [0x7_0000_00E7, 0x7_0000_00E6],
        ])
        var mapping = ModifierMapping([.option: .control])
        precondition(mapping[.option] == .control && mapping[.control] == .control && mapping.table.count == 2)
        mapping[.option] = .option
        precondition(mapping.isIdentity && mapping.table.isEmpty && mapping == ModifierMapping())
    }

    static func checkApps() throws {
        var rules = KeyboardSwapRules()
        let device = KeyboardDevice(name: "Keyboard", isBuiltIn: true, vendorID: 1, productID: 2,
                                    serial: nil, physicalID: nil, transport: "USB", location: 0)
        rules.add(AppModifierRule(appID: "a", name: "A"))
        rules.add(AppModifierRule(appID: "b", name: "B", kind: .controlCommand))
        rules.add(AppModifierRule(appID: "a", name: "重复的", kind: .custom))
        precondition(rules.apps.map(\.name) == ["A", "B"])
        precondition(rules.mapping(for: device, in: "a") != rules.mapping(for: device, in: "b"))

        // 换成自定义时从原来的改法开始；换去别的改法再换回来，自定义的内容还在。
        rules.edit("a") { $0.change(to: .custom) }
        precondition(rules.mapping(in: "a") == .swapping(.option, .command))
        rules.edit("a") { $0.setCustom(.command, to: .command) }
        rules.edit("a") { $0.setCustom(.shift, to: .control) }
        let custom = ModifierMapping([.option: .command, .shift: .control])
        precondition(rules.mapping(in: "a") == custom)
        rules.edit("a") { $0.change(to: .controlCommand) }
        rules.edit("a") { $0.change(to: .custom) }
        precondition(rules.mapping(in: "a") == custom)
        // 自定义里四个键都不变，等于不改。
        for key in ShortcutModifier.allCases { rules.edit("b") { $0.setCustom(key, to: key) } }
        precondition(rules.mapping(in: "b") == nil)

        rules[device] = false
        precondition(rules.mapping(for: device, in: "a") == nil)
        let restored = try JSONDecoder().decode(KeyboardSwapRules.self, from: JSONEncoder().encode(rules))
        precondition(restored == rules)
        rules.remove("a")
        precondition(rules.apps.map(\.appID) == ["b"] && rules.mapping(in: "a") == nil)
    }
}
