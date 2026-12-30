import Foundation

/// 后台程序写给界面看的文字，翻译取自外层的 Penknife.app。
///
/// 这个程序自己没有语言文件，直接向外层应用取词时系统会一律给英文，所以要先挑好语言再取。
func agentText(_ text: String.LocalizationValue) -> String {
    String(localized: text, bundle: agentLanguage)
}

private let agentLanguage: Bundle = {
    // 程序放在 Penknife.app/Contents/Helpers 里，往上三层就是应用本身。
    let url = Bundle.main.executableURL?
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard let url, let app = Bundle(url: url) else { return .main }
    // 用户可以在系统设置里给 Penknife 单独指定语言，没有指定时这里取到的是系统语言。
    let preferred = CFPreferencesCopyAppValue("AppleLanguages" as CFString, "com.local.toolbox" as CFString)
    let language = Bundle.preferredLocalizations(from: app.localizations, forPreferences: preferred as? [String]).first
    return language.flatMap { app.url(forResource: $0, withExtension: "lproj") }.flatMap(Bundle.init(url:)) ?? app
}()
