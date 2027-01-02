import AppKit

// swiftc -swift-version 6 Toolbox/Core/AI/*.swift Toolbox/Core/HotKey/*.swift Toolbox/Core/{Log,FloatingPanel,PasteboardContent,PasteboardGuard,SelectedText}.swift Tests/PronunciationTests.swift -o build/PronunciationTests && build/PronunciationTests
// 单词音标和“读哪一边”。词条是照系统词典的结构编的，不发出声音、不联网。
@main
@MainActor
struct PronunciationTests {
    static func main() {
        checkSingleWord()
        checkEntries()
        checkSpoken()
        checkForeignText()
        checkSystemDictionary()
        print("PronunciationTests passed")
    }

    static func checkSingleWord() {
        let words = [" hello,\n": "hello", "“record”": "record", "don’t": "don't", "well-known": "well-known", "US": "US"]
        for (text, word) in words { check(Pronunciation.singleWord(in: text) == word, text) }
        for text in ["take off", "foo_bar", "v2", "苹果", "", "...", "a.b", String(repeating: "a", count: 60)] {
            check(Pronunciation.singleWord(in: text) == nil, text)
        }
    }

    // MARK: - 词条

    static func symbols(_ british: String?, _ american: String?) -> String {
        [("BrE", british), ("AmE", american)].compactMap { dialect, text in
            text.map { "<span class=\"prx\"><span>\(dialect) </span><span dialect=\"\(dialect)\" class=\"ph\">\($0)</span>, </span>" }
        }.joined()
    }

    static func group(_ part: String, _ symbols: String = "") -> String {
        "<span class=\"gramb x_xd0 hasSn\"><span class=\"x_xdh\"><span class=\"ps\">\(part) </span>\(symbols)</span></span>"
    }

    static func entry(_ title: String, _ header: String, _ body: String) -> String {
        """
        <html xmlns:d="http://www.apple.com/DTDs/DictionaryService-1.0.rng"><body>\
        <d:entry d:title="\(title)" class="entry"><span class="hwg x_xh0">\(title)\(header)</span>\(body)</d:entry>\
        </body></html>
        """
    }

    static func checkEntries() {
        // 音标跟着词性走，及物、不及物动词的读音相同，合成一行。
        let record = Pronunciation(word: "record", entries: [entry("record", "", [
            group("noun", symbols("n1", "n2")),
            group("transitive verb", symbols("v1", "v2")),
            group("intransitive verb", symbols("v1", "v2")),
        ].joined())])
        check(record?.readings == [
            .init(parts: [.noun], british: ["n1"], american: ["n2"]),
            .init(parts: [.verb], british: ["v1"], american: ["v2"]),
        ], "按词性分行")

        // 分成两个词条的也一行一种；缺英音的照样显示；短语里的音标不算。
        let phrase = "<span class=\"pvb\">\(group("noun", symbols("x", "x")))</span>"
        let present = Pronunciation(word: "present", entries: [
            entry("present", symbols(nil, "a"), group("adjective") + phrase),
            entry("present", "", group("noun", symbols(nil, "a")) + group("transitive verb", symbols("b", "c")) + group("reflexive verb")),
        ])
        check(present?.readings == [
            .init(parts: [.adjective, .noun], british: [], american: ["a"]),
            .init(parts: [.verb], british: ["b"], american: ["c"]),
        ], "两个词条")

        // 查变形：有自己的词条就只用自己的，没有才用原形。
        let think = entry("think", symbols("t", "t"), group("verb"))
        let thought = Pronunciation(word: "thought", entries: [think, entry("thought", symbols("o", "o"), group("noun"))])
        check(thought?.headword == "thought" && thought?.readings.first?.british == ["o"], "thought 不能用 think 的")
        check(Pronunciation(word: "thinks", entries: [think])?.headword == "think", "原形")

        // 大小写一样的优先，没有时不分大小写。
        let polish = [entry("Polish", symbols("P", nil), ""), entry("polish", symbols("p", nil), "")]
        check(Pronunciation(word: "polish", entries: polish)?.readings.map(\.british) == [["p"]], "大小写")
        check(Pronunciation(word: "POLISH", entries: polish)?.readings.count == 2, "全大写")

        // 混进来的汉字、单个字母不算原形；没有音标就当没查到。
        check(Pronunciation(word: "can", entries: [entry("参", symbols("x", nil), "")]) == nil, "拼音")
        check(Pronunciation(word: "US", entries: [entry("U", symbols("x", nil), "")]) == nil, "单个字母")
        check(Pronunciation(word: "a", entries: [entry("a", "", group("noun")), "不是词条"]) == nil, "没有音标")
    }

    static func checkSpoken() {
        func american(_ text: String) -> String? { Pronunciation.Reading(american: [text]).spoken?.symbols }
        check(american("kəp") == "kʌp" && american("ˈməðər") == "ˈmʌðər", "重读的 ə")
        check(american("wərld") == "wərld" && american("əˈbaʊt") == "əˈbaʊt" && american("ðə") == "ðə", "不该换的 ə")
        check(american("ˈæp(ə)l") == "ˈæpl" && american("əbˈdʒɛk(t)") == "əbˈdʒɛkt", "括号里的音")
        let british = Pronunciation.Reading(british: ["tʌɪm"]).spoken
        check(british?.symbols == "taɪm" && british?.language == "en-GB", "只有英音时读英音")
    }

    // MARK: - 读哪一边

    static func checkForeignText() {
        func model(_ original: String?, _ answer: AIAnswer?) -> ResultPanel.Model {
            let model = ResultPanel.Model(title: "")
            model.original = .init(text: original)
            model.answer = answer
            return model
        }
        check(model("hello", nil).foreignText == "hello", "外语原文不用等译文")
        check(model("苹果", nil).foreignText == nil, "译文还没有")
        check(model("苹果", AIAnswer(text: "apple")).foreignText == "apple", "中文读译文")
        check(model(nil, AIAnswer(text: "这是一张图里的文字")).foreignText == nil, "图片译成中文")
        check(model(nil, AIAnswer(text: "This is the text in a picture")).foreignText != nil, "图片译成英文")
        check(ResultPanel.Model(title: "").foreignText == nil, "不是翻译")
        for text in ["这个 API 怎么用？", "你好", "請問這個怎麼用"] { check(Speaker.isChinese(text), text) }
        for text in ["こんにちは、元気ですか", "How are you?", "take off", "안녕하세요"] { check(!Speaker.isChinese(text), text) }
    }

    /// 真的查一次系统词典。这台电脑没下载这本词典时跳过。
    static func checkSystemDictionary() {
        let start = ContinuousClock.now
        guard let live = SystemDictionary.pronunciation(of: "live") else {
            print("没有《牛津英汉汉英词典》，跳过")
            return
        }
        print("第一次查用了 \(ContinuousClock.now - start)")
        check(live.readings.count == 2, "live")
        check(SystemDictionary.pronunciation(of: "record")?.readings.count == 2, "record")
        check(SystemDictionary.pronunciation(of: "thought")?.headword == "thought", "thought")
        check(SystemDictionary.pronunciation(of: "apples")?.headword == "apple", "apples")
    }

    static func check(_ condition: Bool, _ message: String) {
        guard condition else {
            print("失败：\(message)")
            exit(1)
        }
    }
}
