import Foundation

// swiftc Toolbox/Tools/InputDevices/KeyboardSwapRules.swift Tests/KeyboardSwapRulesTests.swift -o build/KeyboardSwapRulesTests && build/KeyboardSwapRulesTests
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
        precondition(!disabled.resolveLegacyModels([a, builtIn]) && !disabled[a] && !disabled[builtIn])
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
        // 从其他应用进入 Windows App，再切回来。内置和外接键盘遵循同一条规则。
        for windows in [false, true, false] {
            for device in [builtIn, a, later] {
                precondition(reconnected.shouldSwap(device, inWindowsApp: windows) == windows)
            }
            precondition(!reconnected.shouldSwap(b, inWindowsApp: windows))
            precondition(!disabled.shouldSwap(builtIn, inWindowsApp: windows))
            precondition(!disabled.shouldSwap(a, inWindowsApp: windows))
        }
        print("KeyboardSwapRulesTests passed")
    }
}
