import Foundation

/// 同一个动作的多种触发方式，按录入顺序显示。清掉最后一项时，整个绑定为 nil。
struct ShortcutBindings: Codable, Hashable, Sendable {
    let values: [KeyCombo]

    init?(_ combos: [KeyCombo]) {
        guard !combos.isEmpty else { return nil }
        var seen = Set<KeyCombo>()
        values = combos.filter { seen.insert($0).inserted }
    }

    /// 保留原来单个快捷键的字段，只有追加的快捷键才写到 alternatives。
    private enum Keys: String, CodingKey { case alternatives }

    init(from decoder: Decoder) throws {
        let first = try KeyCombo(from: decoder)
        let container = try decoder.container(keyedBy: Keys.self)
        let others = try container.decodeIfPresent([KeyCombo].self, forKey: .alternatives) ?? []
        var seen: Set<KeyCombo> = [first]
        values = [first] + others.filter { seen.insert($0).inserted }
    }

    func encode(to encoder: Encoder) throws {
        try values[0].encode(to: encoder)
        if values.count > 1 {
            var container = encoder.container(keyedBy: Keys.self)
            try container.encode(Array(values.dropFirst()), forKey: .alternatives)
        }
    }

    /// 传入 nil 作为原快捷键表示追加，作为新快捷键表示移除。重复录入时保留原设置。
    func replacing(_ original: KeyCombo?, with new: KeyCombo?) -> Self? {
        var updated = values
        if let new, values.contains(new) { return self }
        if let original {
            guard let index = updated.firstIndex(of: original) else { return self }
            if let new { updated[index] = new } else { updated.remove(at: index) }
        } else if let new {
            updated.append(new)
        }
        return Self(updated)
    }
}
