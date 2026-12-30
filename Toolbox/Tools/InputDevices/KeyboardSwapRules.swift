import Foundation

/// 同一把键盘可能上报多个 HID 接口。界面、持久化和实际改键使用同一个设备标识。
struct KeyboardDevice: Identifiable, Equatable {
    let id: String
    let name: String
    let isBuiltIn: Bool
    let modelID: String

    init(name: String, isBuiltIn: Bool, vendorID: Int, productID: Int,
         serial: String?, physicalID: String?, transport: String, location: Int) {
        self.isBuiltIn = isBuiltIn
        self.name = isBuiltIn ? String(localized: "内置键盘") : name
        modelID = Self.modelID(vendorID, productID)
        if isBuiltIn {
            id = "built-in"
        } else if let serial = Self.identifier(serial) {
            id = "\(modelID)/serial/\(serial)"
        } else if let physicalID = Self.identifier(physicalID) {
            id = "\(modelID)/device/\(physicalID)"
        } else {
            // 没有序列号的 USB 接收器用端口区分。不要保存每次重连都会变的注册表条目编号。
            id = "\(modelID)/\(transport)/\(location)"
        }
    }

    static func modelID(_ vendor: Int, _ product: Int) -> String { "\(vendor):\(product)" }

    private static func identifier(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              value.contains(where: { $0 != "0" && $0 != "-" && $0 != ":" })
        else { return nil }
        return value
    }

    static func list(_ devices: [Self]) -> [Self] {
        var seen = Set<String>()
        return devices.filter { seen.insert($0.id).inserted }.sorted {
            if $0.isBuiltIn != $1.isBuiltIn { return $0.isBuiltIn }
            if $0.name != $1.name { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return $0.id < $1.id
        }
    }
}

struct KeyboardSwapRules: Codable, Equatable {
    private var choices: [String: Bool] = [:]

    init() {}

    // 旧版有总开关和按型号保存的名单。只迁移当时真正生效的选项，包括尚未接回来的键盘。
    private enum Keys: String, CodingKey { case choices, isEnabled, swapsBuiltIn, externalModels }
    private struct OldModel: Decodable { let vendorID: Int, productID: Int }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        if let saved = try values.decodeIfPresent([String: Bool].self, forKey: .choices) {
            choices = saved
        } else if try values.decodeIfPresent(Bool.self, forKey: .isEnabled) == true {
            choices["built-in"] = try values.decodeIfPresent(Bool.self, forKey: .swapsBuiltIn) ?? false
            for model in try values.decodeIfPresent([OldModel].self, forKey: .externalModels) ?? [] {
                choices[KeyboardDevice.modelID(model.vendorID, model.productID)] = true
            }
        }
    }

    /// 旧名单里的型号首次接入时，把偏好落到当时连接的每一把键盘上。
    mutating func resolveLegacyModels(_ keyboards: [KeyboardDevice]) -> Bool {
        let external = keyboards.filter { !$0.isBuiltIn }
        var changed = false
        for (model, devices) in Dictionary(grouping: external, by: \.modelID) {
            guard let saved = choices.removeValue(forKey: model) else { continue }
            for device in devices where choices[device.id] == nil { choices[device.id] = saved }
            changed = true
        }
        return changed
    }

    subscript(_ keyboard: KeyboardDevice) -> Bool {
        get { choices[keyboard.id] ?? false }
        set { choices[keyboard.id] = newValue }
    }

    func shouldSwap(_ keyboard: KeyboardDevice, inWindowsApp: Bool) -> Bool {
        self[keyboard] && inWindowsApp
    }
}
