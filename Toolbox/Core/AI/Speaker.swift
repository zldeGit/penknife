import AVFoundation
import NaturalLanguage
import Observation

/// 用系统自带的语音朗读。同一时间只读一段，读新的会停掉旧的。
@MainActor
@Observable
final class Speaker: NSObject {
    static let shared = Speaker()

    /// 正在读的是哪个按钮的内容。owner 是它所在的小窗口；reading 是第几行读音，读整段时为 nil。
    struct Source: Hashable {
        let owner: ObjectIdentifier
        var reading: Int?
    }

    private(set) var current: Source?

    /// 读的时候才创建，读完就放掉，平时不占内存。
    @ObservationIgnored private var synthesizer: AVSpeechSynthesizer?

    /// 读一段话。正在读的就是它时，改为停下。
    func toggle(_ source: Source, text: String) {
        let language = Self.language(of: text)
        toggle(source, AVSpeechUtterance(string: text), language: language)
    }

    /// 按指定的音标读一个单词。
    func toggle(_ source: Source, word: String, reading: Pronunciation.Reading) {
        guard let spoken = reading.spoken else { return }
        let text = NSAttributedString(
            string: word, attributes: [.init(AVSpeechSynthesisIPANotationAttribute): spoken.symbols]
        )
        toggle(source, AVSpeechUtterance(attributedString: text), language: spoken.language)
    }

    /// 小窗口关掉时，停下它正在读的内容。
    func stop(owner: ObjectIdentifier) {
        if current?.owner == owner { stop() }
    }

    private func stop() {
        synthesizer?.stopSpeaking(at: .immediate)
        synthesizer = nil
        current = nil
    }

    private func toggle(_ source: Source, _ utterance: AVSpeechUtterance, language: String?) {
        let wasCurrent = current == source
        stop()
        guard !wasCurrent else { return }
        // 认不出语言、或者没有这种语言的语音时不指定，由系统用默认的语音读。
        utterance.voice = language.flatMap(Self.voice)
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        self.synthesizer = synthesizer
        current = source
        synthesizer.speak(utterance)
    }

    // MARK: - 语言和语音

    nonisolated static func language(of text: String) -> String? {
        // 单个单词太短，系统常认错语言，直接当英文。
        if Pronunciation.singleWord(in: text) != nil { return "en-US" }
        let recognizer = NLLanguageRecognizer()
        // 开头一段就够判断了。
        recognizer.processString(String(text.prefix(1000)))
        return recognizer.dominantLanguage?.rawValue
    }

    nonisolated static func isChinese(_ text: String) -> Bool {
        language(of: text)?.hasPrefix("zh") == true
    }

    /// 这种语言里音质最好的语音：用户在系统设置里下载了高品质的，就用下载的。
    private static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        let standard = switch language {
        case "en": AVSpeechSynthesisVoice(language: "en-US")
        case "zh-Hans": AVSpeechSynthesisVoice(language: "zh-CN")
        case "zh-Hant": AVSpeechSynthesisVoice(language: "zh-TW")
        default: AVSpeechSynthesisVoice(language: language)
            ?? AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix(language + "-") }
        }
        guard let standard else { return nil }
        let best = AVSpeechSynthesisVoice.speechVoices()
            .filter {
                $0.language == standard.language
                    && $0.voiceTraits.isDisjoint(with: [.isNoveltyVoice, .isPersonalVoice])
            }
            .max { $0.quality.rawValue < $1.quality.rawValue }
        guard let best, best.quality.rawValue > standard.quality.rawValue else { return standard }
        return best
    }
}

extension Speaker: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finished = ObjectIdentifier(synthesizer)
        Task { @MainActor in
            // 读完的可能是已经被换掉的那一段。
            guard let current = self.synthesizer, ObjectIdentifier(current) == finished else { return }
            self.stop()
        }
    }
}
