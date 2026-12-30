import CoreGraphics
import Foundation
import Vision

/// 把图片里的文字识别出来。用的是系统自带的文字识别，在本机完成，不联网，不需要 AI 接口。
enum TextRecognizer {
    /// 返回识别出的文字，一行一段，按从上到下的顺序。图里没有字时返回空字符串。
    static func recognize(_ image: CGImage) async throws -> String {
        var request = RecognizeTextRequest()
        // 要"准"的那一档。它比"快"的那一档慢一点，但中文和小字认得明显更好。
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = [
            Locale.Language(identifier: "zh-Hans"),
            Locale.Language(identifier: "zh-Hant"),
            Locale.Language(identifier: "en-US"),
        ]
        let observations = try await request.perform(on: image, orientation: nil)
        return observations
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }
}
