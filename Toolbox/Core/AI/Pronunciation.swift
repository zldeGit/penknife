import CoreServices
import Foundation

/// 一个英文单词的音标。多音词有好几行，一行一种读音。
struct Pronunciation: Equatable, Sendable {
    /// 词性。只分大类，及物、不及物动词都算动词。
    enum Part: Sendable {
        case noun, verb, adjective, adverb, pronoun, preposition, conjunction
        case determiner, article, exclamation, abbreviation

        /// 词典里的写法，例如 "transitive verb"、"plural noun"。认不出来的返回 nil。
        init?(_ label: String) {
            let words = label.lowercased().split { !$0.isLetter }
            // "past tense"、"past participle" 是动词的变形。
            if words.first == "past" { self = .verb; return }
            switch words.last {
            case "noun": self = .noun
            case "verb": self = .verb
            case "adjective": self = .adjective
            case "adverb": self = .adverb
            case "pronoun": self = .pronoun
            case "preposition": self = .preposition
            case "conjunction": self = .conjunction
            case "determiner": self = .determiner
            case "article": self = .article
            case "exclamation": self = .exclamation
            case "abbreviation": self = .abbreviation
            default: return nil
            }
        }

        var name: String {
            switch self {
            case .noun: String(localized: "名词")
            case .verb: String(localized: "动词")
            case .adjective: String(localized: "形容词")
            case .adverb: String(localized: "副词")
            case .pronoun: String(localized: "代词")
            case .preposition: String(localized: "介词")
            case .conjunction: String(localized: "连词")
            case .determiner: String(localized: "限定词")
            case .article: String(localized: "冠词")
            case .exclamation: String(localized: "感叹词")
            case .abbreviation: String(localized: "缩写")
            }
        }
    }

    /// 一种读音。同一种读音可能有几个都对的写法，例如 either。词典有时只给英音或只给美音。
    struct Reading: Equatable, Sendable {
        var parts: [Part] = []
        var british: [String] = []
        var american: [String] = []
    }

    /// 词典里的词。查的是变形（例如 apples）、词典又没有单独收时，这里是原形（apple）。
    let headword: String
    let readings: [Reading]

    // MARK: - 是不是一个单词

    /// 整段文字就是一个英文单词时返回它，去掉两头的空格和标点。不是就返回 nil。
    static func singleWord(in text: String) -> String? {
        // 选中的可能是很长的文章，先看长度，不用整篇处理。
        guard text.utf8.count <= 80 else { return nil }
        let word = text
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols))
            .replacingOccurrences(of: "’", with: "'")
        guard word.count <= 40,
              word.wholeMatch(of: /[A-Za-z]+(?:['\-][A-Za-z]+)*/) != nil else { return nil }
        return word
    }

    // MARK: - 从词条里取音标

    /// - Parameter entries: 词典返回的词条（XHTML）。查变形时会混进原形的词条，例如查 thought 先给出 think。
    init?(word: String, entries: [String]) {
        let titled = entries.compactMap { entry in Self.title(of: entry).map { (title: $0, entry: entry) } }
        // 大小写也一样的优先：Polish 和 polish 读音不同。
        var matches = titled.filter { $0.title == word }
        if matches.isEmpty {
            matches = titled.filter { $0.title.caseInsensitiveCompare(word) == .orderedSame }
        }
        if matches.isEmpty, let base = titled.first(where: { Self.isBase($0.title, of: word) })?.title {
            matches = titled.filter { $0.title == base }
        }
        guard let headword = matches.first?.title else { return nil }

        var readings: [Reading] = []
        for reading in matches.flatMap({ Self.readings(in: $0.entry) }) {
            if let index = readings.firstIndex(where: {
                $0.british == reading.british && $0.american == reading.american
            }) {
                readings[index].parts += reading.parts.filter { !readings[index].parts.contains($0) }
            } else {
                readings.append(reading)
            }
        }
        guard !readings.isEmpty else { return nil }
        self.headword = headword
        self.readings = readings
    }

    /// 词典还会按拼音返回汉字，缩写会返回单个字母，这些都不是原形。
    private static func isBase(_ title: String, of word: String) -> Bool {
        title.count > 1 && singleWord(in: title) == title
            && title.first?.lowercased() == word.first?.lowercased()
    }

    /// 只看开头，不解析整个词条：常用词的词条有十几万字。
    private static func title(of entry: String) -> String? {
        guard let match = entry.prefix(2000).firstMatch(of: /d:title="([^"]*)"/) else { return nil }
        return CFXMLCreateStringByUnescapingEntities(nil, String(match.1) as CFString, nil) as String
    }

    private static func readings(in entry: String) -> [Reading] {
        guard let document = try? XMLDocument(xmlString: entry, options: .nodeLoadExternalEntitiesNever),
              let root = (try? document.nodes(forXPath: "//*[local-name()='entry']"))?.first
        else { return [] }

        // 音标写在词头后面的，管整个词条；写在某个词性后面的，管它和后面没写音标的词性。
        // 短语也有自己的词性，但不是词条的直接下级，不会混进来。
        var result = [reading(under: children(of: root, "hwg"))]
        for group in children(of: root, "gramb") {
            let heading = children(of: group, "x_xdh")
            let own = reading(under: heading)
            if !own.british.isEmpty || !own.american.isEmpty { result.append(own) }
            for label in heading.flatMap({ children(of: $0, "ps") }) {
                guard let part = Part(label.stringValue ?? ""),
                      !result[result.count - 1].parts.contains(part) else { continue }
                result[result.count - 1].parts.append(part)
            }
        }
        return result.filter { !$0.british.isEmpty || !$0.american.isEmpty }
    }

    private static func reading(under nodes: [XMLElement]) -> Reading {
        var reading = Reading()
        for symbol in nodes.flatMap({ children(of: $0, "prx") }).flatMap({ children(of: $0, "ph") }) {
            let text = (symbol.stringValue ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ", \n"))
            guard !text.isEmpty else { continue }
            switch symbol.attribute(forName: "dialect")?.stringValue {
            case "BrE": reading.british.append(text)
            case "AmE": reading.american.append(text)
            default: break
            }
        }
        return reading
    }

    /// 直接下级里类名是 name 的。不用 XPath 的“//”：2027-01-02 试出来它会把后面兄弟节点里的也找出来。
    private static func children(of node: XMLNode, _ name: String) -> [XMLElement] {
        (node.children ?? []).compactMap { $0 as? XMLElement }.filter {
            $0.attribute(forName: "class")?.stringValue?.split(separator: " ").first.map(String.init) == name
        }
    }
}

// MARK: - 朗读用的音标

extension Pronunciation.Reading {
    /// 交给系统语音的音标和口音。有美音就用美音：2027-01-02 拿几十个词比过，系统按美音音标读得更准。
    var spoken: (symbols: String, language: String)? {
        if let symbols = american.first { return (Self.american(symbols), "en-US") }
        if let symbols = british.first { return (Self.british(symbols), "en-GB") }
        return nil
    }

    private static let vowels = "aeiouæɑɒɔəɜɛɪʊʌ"

    /// 词典的美音把 cup 写成 kəp，照着读会含糊。重读的、单音节词里的 ə 换成 ʌ，后面跟着 r 的不换。
    private static func american(_ symbols: String) -> String {
        resolvingOptional(symbols)
            .replacingOccurrences(
                of: "([ˈˌ][^\(vowels)]*)ə(?=[^r])", with: "$1ʌ", options: .regularExpression
            )
            .replacingOccurrences(
                of: "^([^\(vowels)ˈˌ]*)ə(?=[^r\(vowels)][^\(vowels)]*$)", with: "$1ʌ", options: .regularExpression
            )
    }

    /// 词典的英音用的是牛津自己的几个写法，换成系统语音认得的。
    private static func british(_ symbols: String) -> String {
        resolvingOptional(symbols)
            .replacingOccurrences(of: "ʌɪ", with: "aɪ")
            .replacingOccurrences(of: "ɛː", with: "ɛə")
            .replacingOccurrences(of: "əː", with: "ɜ")
            .replacingOccurrences(of: "əʊ", with: "oʊ")
            .replacingOccurrences(of: "a(?![ɪʊ])", with: "æ", options: .regularExpression)
            .replacingOccurrences(of: "ː", with: "")
    }

    /// 括号里是可读可不读的音。ə 不读更自然，其他的照读，不然 object 结尾会少个 t。
    private static func resolvingOptional(_ symbols: String) -> String {
        symbols.replacingOccurrences(of: "(ə)", with: "")
            .replacingOccurrences(of: "[()]", with: "", options: .regularExpression)
    }
}

// MARK: - 系统词典

/// 系统自带的《牛津英汉汉英词典》。
///
/// 系统公开的查词接口不能指定词典，read 会先查到别的词典里去，所以用了没有公开的接口。
/// 系统升级后接口没了，或者用户没下载这本词典，就查不到，界面上不显示音标。
@MainActor
enum SystemDictionary {
    private typealias Available = @convention(c) () -> Unmanaged<CFSet>?
    private typealias Identifier = @convention(c) (CFTypeRef) -> Unmanaged<CFString>?
    private typealias Search = @convention(c) (CFTypeRef, CFString, Int, Int) -> Unmanaged<CFArray>?
    private typealias Content = @convention(c) (CFTypeRef, Int) -> Unmanaged<CFString>?

    private static let available = symbol("DCSCopyAvailableDictionaries", as: Available.self)
    private static let identifier = symbol("DCSDictionaryGetIdentifier", as: Identifier.self)
    private static let search = symbol("DCSCopyRecordsForSearchString", as: Search.self)
    private static let content = symbol("DCSRecordCopyData", as: Content.self)

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else {
            Log.info("系统词典接口不可用：\(name)")
            return nil
        }
        return unsafeBitCast(pointer, to: type)
    }

    /// 第一次用到时才去找，之后一直留着。
    private static let englishChinese: CFTypeRef? = {
        guard let identifier, let all = available?()?.takeRetainedValue() as NSSet? else { return nil }
        for case let dictionary as AnyObject in all
        where identifier(dictionary)?.takeUnretainedValue() as String? == "com.apple.dictionary.zh_CN-en.OCD" {
            return dictionary
        }
        return nil
    }()

    static func pronunciation(of word: String) -> Pronunciation? {
        guard let search, let content, let englishChinese,
              let records = search(englishChinese, word as CFString, 0, 0)?.takeRetainedValue() as [AnyObject]?
        else { return nil }
        return Pronunciation(
            word: word, entries: records.compactMap { content($0, 0)?.takeRetainedValue() as String? }
        )
    }
}
