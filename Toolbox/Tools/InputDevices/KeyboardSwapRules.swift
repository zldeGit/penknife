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

/// 四个修饰键各自当作哪个键用。没写的保持原样。
struct ModifierMapping: Codable, Equatable {
    private var targets: [String: String] = [:]

    init(_ pairs: [ShortcutModifier: ShortcutModifier] = [:]) {
        for (key, target) in pairs { self[key] = target }
    }

    static func swapping(_ a: ShortcutModifier, _ b: ShortcutModifier) -> Self { Self([a: b, b: a]) }

    subscript(_ key: ShortcutModifier) -> ShortcutModifier {
        get { targets[key.rawValue].flatMap(ShortcutModifier.init) ?? key }
        set { targets[key.rawValue] = newValue == key ? nil : newValue.rawValue }
    }

    var isIdentity: Bool { ShortcutModifier.allCases.allSatisfy { self[$0] == $0 } }

    /// 交给系统的改键表，左右两个键分别改，左边的还是左边。
    var table: [(source: Int, target: Int)] {
        ShortcutModifier.allCases.filter { self[$0] != $0 }.flatMap { key in
            zip(key.keyboardUsages, self[key].keyboardUsages).map { (source: $0, target: $1) }
        }
    }
}

extension ShortcutModifier {
    /// 左右两个键在键盘标准（USB HID）里的编号。
    var keyboardUsages: [Int] {
        let left = switch self {
        case .control: 0x7_0000_00E0
        case .shift: 0x7_0000_00E1
        case .option: 0x7_0000_00E2
        case .command: 0x7_0000_00E3
        }
        return [left, left + 4]
    }
}

/// 清单里的一行：某个应用在最前面时，修饰键怎么改。
struct AppModifierRule: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case optionCommand, controlCommand, custom
    }

    /// 应用的唯一标识，例如 com.microsoft.rdc.macos。
    let appID: String
    /// 添加时的名字。应用被删掉、查不到现在的名字时用它。
    var name: String
    private(set) var kind: Kind
    private var custom = ModifierMapping()

    var id: String { appID }

    init(appID: String, name: String, kind: Kind = .optionCommand) {
        self.appID = appID
        self.name = name
        self.kind = kind
    }

    var mapping: ModifierMapping {
        switch kind {
        case .optionCommand: .swapping(.option, .command)
        case .controlCommand: .swapping(.control, .command)
        case .custom: custom
        }
    }

    /// 换成自定义时，从正在用的改法开始调，不用从头设。以前自定义过的保留原来的。
    mutating func change(to kind: Kind) {
        if kind == .custom, custom.isIdentity { custom = mapping }
        self.kind = kind
    }

    mutating func setCustom(_ key: ShortcutModifier, to target: ShortcutModifier) {
        change(to: .custom)
        custom[key] = target
    }
}

/// 哪些应用要改修饰键、对哪几把键盘生效。
struct KeyboardSwapRules: Codable, Equatable {
    private(set) var apps: [AppModifierRule] = []
    private var choices: [String: Bool] = [:]
    /// 没单独设过的键盘算不算生效。新用户加了应用就希望马上能用，所以算；
    /// 从旧版搬过来的保持旧版的习惯，不算，免得别的键盘突然变了。
    private var includesNewKeyboards = true

    init() {}

    // 旧版只能在 Windows App 里互换 Option 和 Command，没有 apps 这一项。
    // 更早的版本有总开关和按型号保存的名单，只迁移当时真正生效的选项，包括尚未接回来的键盘。
    private enum Keys: String, CodingKey {
        case apps, choices, includesNewKeyboards, isEnabled, swapsBuiltIn, externalModels
    }
    private struct OldModel: Decodable { let vendorID: Int, productID: Int }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        if let saved = try values.decodeIfPresent([AppModifierRule].self, forKey: .apps) {
            apps = saved
            choices = try values.decodeIfPresent([String: Bool].self, forKey: .choices) ?? [:]
            includesNewKeyboards = try values.decodeIfPresent(Bool.self, forKey: .includesNewKeyboards) ?? true
            return
        }

        var old: [String: Bool] = [:]
        if let saved = try values.decodeIfPresent([String: Bool].self, forKey: .choices) {
            old = saved
        } else if try values.decodeIfPresent(Bool.self, forKey: .isEnabled) == true {
            old["built-in"] = try values.decodeIfPresent(Bool.self, forKey: .swapsBuiltIn) ?? false
            for model in try values.decodeIfPresent([OldModel].self, forKey: .externalModels) ?? [] {
                old[KeyboardDevice.modelID(model.vendorID, model.productID)] = true
            }
        }
        // 从没打开过的，等于没用过这个功能，按新用户处理。
        guard old.values.contains(true) else { return }
        apps = [AppModifierRule(appID: "com.microsoft.rdc.macos", name: "Windows App")]
        choices = old
        includesNewKeyboards = false
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Keys.self)
        try values.encode(apps, forKey: .apps)
        try values.encode(choices, forKey: .choices)
        try values.encode(includesNewKeyboards, forKey: .includesNewKeyboards)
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

    // MARK: - 应用清单

    /// 一个应用只有一行，已经有的不重复加。
    mutating func add(_ rule: AppModifierRule) {
        guard !apps.contains(where: { $0.id == rule.id }) else { return }
        apps.append(rule)
    }

    mutating func remove(_ id: String) { apps.removeAll { $0.id == id } }

    mutating func edit(_ id: String, _ change: (inout AppModifierRule) -> Void) {
        guard let index = apps.firstIndex(where: { $0.id == id }) else { return }
        change(&apps[index])
    }

    // MARK: - 键盘

    subscript(_ keyboard: KeyboardDevice) -> Bool {
        get { choices[keyboard.id] ?? includesNewKeyboards }
        set { choices[keyboard.id] = newValue }
    }

    /// 这个应用在最前面时，改键表应该是什么。nil 表示不改。
    func mapping(in appID: String?) -> ModifierMapping? {
        guard let mapping = apps.first(where: { $0.appID == appID })?.mapping, !mapping.isIdentity else { return nil }
        return mapping
    }

    func mapping(for keyboard: KeyboardDevice, in appID: String?) -> ModifierMapping? {
        self[keyboard] ? mapping(in: appID) : nil
    }
}
