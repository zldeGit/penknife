import Foundation

/// 一个可以对剪贴板条目做的转换：按钮上写什么，点了之后得到什么。
struct DevConversion: Equatable, Sendable {
    let title: String
    let result: String
}

/// 开发者小工具：认出一段文字是不是时间戳、JSON、Base64 之类，并给出转换结果。
/// 全部是本机上的纯计算，不联网，不依赖界面；只在用户打开剪贴板列表时才会被调用。
enum DevTools {
    /// 超过这个长度的文字不做识别，免得打开列表时卡一下。
    static let maxLength = 200_000

    /// 这段文字能做哪些转换。认不出来就返回空。
    static func conversions(for raw: String) -> [DevConversion] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maxLength else { return [] }

        // 下面几种是"整段文字就是这个东西"，认出一种就不再往下猜。
        if let result = decodeJWT(text) {
            return [DevConversion(title: String(localized: "解析 JWT"), result: result)]
        }
        if let result = timestampToDate(text) {
            return [DevConversion(title: String(localized: "转成时间"), result: result)]
        }
        if isJSON(text) {
            // 挤在一行的给"格式化"，已经分行的给"压成一行"。
            let reformatted = text.contains("\n")
                ? DevConversion(title: String(localized: "压成一行"), result: reformatJSON(text, pretty: false))
                : DevConversion(title: String(localized: "格式化 JSON"), result: reformatJSON(text, pretty: true))
            // 接口返回的 JSON 里，中文常常是 \u4e2d 这种写法。有的话再多给一个"还原"按钮，还原后的内容排好版方便看。
            if let readable = decodeUnicodeEscapes(reformatJSON(text, pretty: true)) {
                return [reformatted, DevConversion(title: String(localized: "还原 \\u 转义"), result: readable)]
            }
            return [reformatted]
        }
        if let result = decodeBase64(text) {
            return [DevConversion(title: String(localized: "Base64 解码"), result: result)]
        }

        // 这两种是"文字里夹着编码"，可以同时出现。
        var list: [DevConversion] = []
        if let result = decodeURL(text) {
            list.append(DevConversion(title: String(localized: "网址解码"), result: result))
        }
        if let result = decodeUnicodeEscapes(text) {
            list.append(DevConversion(title: String(localized: "还原 \\u 转义"), result: result))
        }
        return list
    }

    // MARK: - 时间戳

    /// 10 位数字当作秒，13 位当作毫秒。换算出来的年份不在 2000–2100 之间的不认，避免把普通的长数字当成时间。
    static func timestampToDate(_ text: String) -> String? {
        guard text.count == 10 || text.count == 13,
              text.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Double(text)
        else { return nil }
        let date = Date(timeIntervalSince1970: text.count == 13 ? value / 1000 : value)
        let year = Calendar.current.component(.year, from: date)
        guard (2000...2100).contains(year) else { return nil }
        return format(date)
    }

    private static func format(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    // MARK: - JSON

    /// 是不是一段完整的 JSON（最外层是对象或数组）。
    static func isJSON(_ text: String) -> Bool {
        guard let first = text.first, first == "{" || first == "[",
              let data = text.data(using: .utf8)
        else { return false }
        return (try? JSONSerialization.jsonObject(with: data)) != nil
    }

    /// 重新排版一段 JSON。调用前要先用 isJSON 确认它合法。
    ///
    /// 没有用系统的"解析再输出"，因为那样会打乱键的顺序、改动数字的写法（例如 1.0 变成 1）。
    /// 这里只是逐个字符走一遍，调整字符串之外的空白和换行，内容本身一个字都不动。
    static func reformatJSON(_ text: String, pretty: Bool) -> String {
        var output = ""
        var indent = 0
        var inString = false
        var escaped = false
        // 刚写了一个 { 或 [，还不知道它是不是空的。等看到下一个符号再决定要不要换行缩进。
        var pendingOpen = false

        func newline() {
            output.append("\n")
            output.append(String(repeating: "  ", count: indent))
        }

        for character in text {
            if inString {
                output.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                continue
            }
            if character.isWhitespace {
                continue
            }

            let isClosing = character == "}" || character == "]"
            if pendingOpen {
                pendingOpen = false
                if isClosing {
                    // 空的 {} 或 []，保持紧凑，不换行。
                    output.append(character)
                    continue
                }
                if pretty {
                    indent += 1
                    newline()
                }
            } else if isClosing, pretty {
                indent = max(indent - 1, 0)
                newline()
            }

            switch character {
            case "\"":
                inString = true
                output.append(character)
            case "{", "[":
                output.append(character)
                pendingOpen = true
            case ",":
                output.append(character)
                if pretty { newline() }
            case ":":
                output.append(pretty ? ": " : ":")
            default:
                output.append(character)
            }
        }
        return output
    }

    // MARK: - Base64

    /// Base64 是把任意内容编码成一串字母数字的办法。这里只认"解出来是可读文字"的情况。
    static func decodeBase64(_ text: String) -> String? {
        guard text.count >= 8 else { return nil }
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=-_")
        guard text.allSatisfy({ allowed.contains($0) }) else { return nil }

        // 普通的英文单词、纯数字也只由这些字符组成，要排除掉，否则会被误认。
        if text.allSatisfy(\.isNumber) { return nil }
        if text.allSatisfy(\.isLetter) {
            let capitalized = text.prefix(1).uppercased() + text.dropFirst().lowercased()
            if text == text.lowercased() || text == text.uppercased() || text == capitalized {
                return nil
            }
        }

        guard let data = base64Data(text),
              let decoded = String(data: data, encoding: .utf8),
              decoded.count >= 3
        else { return nil }

        // 解出来的东西要大部分是看得见的字符，否则多半只是碰巧能解开的乱码。
        let scalars = decoded.unicodeScalars
        let unreadable = scalars.filter { scalar in
            scalar.properties.generalCategory == .control && !"\n\r\t".unicodeScalars.contains(scalar)
        }.count
        guard Double(unreadable) / Double(scalars.count) < 0.05 else { return nil }
        return decoded
    }

    /// 把 Base64 文字还原成原始数据。兼容网址里用的变体（- 和 _）以及省略末尾等号的写法。
    private static func base64Data(_ text: String) -> Data? {
        var normalized = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while normalized.hasSuffix("=") {
            normalized.removeLast()
        }
        guard !normalized.contains("=") else { return nil }
        switch normalized.count % 4 {
        case 0: break
        case 2: normalized += "=="
        case 3: normalized += "="
        default: return nil
        }
        return Data(base64Encoded: normalized)
    }

    // MARK: - 网址编码

    /// 网址里的中文和符号会被写成 %E4%B8%AD 这样的形式，这里把它还原。
    static func decodeURL(_ text: String) -> String? {
        guard text.range(of: "%[0-9A-Fa-f]{2}", options: .regularExpression) != nil,
              let decoded = text.removingPercentEncoding,
              decoded != text
        else { return nil }
        return decoded
    }

    // MARK: - \u 转义

    /// 接口返回的中文经常是 \u4e2d\u6587 这种形式，这里把它还原成能读的字。
    static func decodeUnicodeEscapes(_ text: String) -> String? {
        guard text.range(of: "\\\\u[0-9A-Fa-f]{4}", options: .regularExpression) != nil else { return nil }
        let source = Array(text.utf16)
        var units: [UInt16] = []
        units.reserveCapacity(source.count)
        var index = 0
        while index < source.count {
            // 0x5C 是反斜杠，0x75 是小写字母 u。
            if source[index] == 0x5C, index + 5 < source.count, source[index + 1] == 0x75,
               let value = UInt16(String(decoding: source[(index + 2)...(index + 5)], as: UTF16.self), radix: 16) {
                units.append(value)
                index += 6
            } else {
                units.append(source[index])
                index += 1
            }
        }
        let decoded = String(decoding: units, as: UTF16.self)
        return decoded == text ? nil : decoded
    }

    // MARK: - JWT

    /// JWT 是登录凭证的一种常见格式：三段用点连起来的 Base64，前两段解开是 JSON。
    /// 这里把头部和内容解出来排好版；第三段是签名，不是文字，不处理。
    static func decodeJWT(_ text: String) -> String? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }),
              let headerData = base64Data(parts[0]),
              let header = String(data: headerData, encoding: .utf8),
              isJSON(header), header.contains("\"alg\""),
              let payloadData = base64Data(parts[1]),
              let payload = String(data: payloadData, encoding: .utf8),
              isJSON(payload)
        else { return nil }

        var result = String(localized: "头部：") + "\n" + reformatJSON(header, pretty: true)
            + "\n\n" + String(localized: "内容：") + "\n" + reformatJSON(payload, pretty: true)

        // 内容里的签发时间、过期时间是时间戳，顺手换成能读的时间。
        if let object = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] {
            let labels = [("iat", String(localized: "签发时间")), ("nbf", String(localized: "生效时间")), ("exp", String(localized: "过期时间"))]
            let lines = labels.compactMap { key, label -> String? in
                guard let seconds = (object[key] as? NSNumber)?.doubleValue else { return nil }
                return String(localized: "\(label)：\(format(Date(timeIntervalSince1970: seconds)))")
            }
            if !lines.isEmpty {
                result += "\n\n" + lines.joined(separator: "\n")
            }
        }
        return result
    }
}
