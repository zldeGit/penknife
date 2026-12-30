import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

/// 第一次使用时的引导：推荐几个快捷键，把授权集中讲清楚。
/// 所有选择先记在这里，点“开始使用”才生效；点“先跳过”什么都不改。
@MainActor
@Observable
final class Welcome {
    struct Choice {
        var isOn: Bool
        var combo: ShortcutBindings
    }

    enum Item: CaseIterable {
        case screenshot, clipboard, translate
    }

    var choices: [Item: Choice]
    var opensAtLogin: Bool
    var showsClickRing: Bool

    @ObservationIgnored private let stores: ToolStores

    /// 新用户按推荐的来；老用户从菜单里重新打开时，显示现在的设置。
    init(stores: ToolStores, isNewUser: Bool) {
        self.stores = stores
        choices = [:]
        opensAtLogin = LoginItem.shared.isOn
        showsClickRing = stores.inputDevices.settings.showsClickFeedback
        for item in Item.allCases {
            let current = combo(of: item)
            let isOn = isNewUser
                ? item != .translate
                : current != nil && !(item == .clipboard && stores.clipboard.isPaused)
            choices[item] = Choice(isOn: isOn, combo: current ?? item.recommended)
        }
    }

    /// 勾上的几项里有没有用不了的按键。有就说明原因，没有返回 nil。
    func issue(for item: Item) -> String? {
        guard let choice = choices[item], choice.isOn else { return nil }
        for other in Item.allCases where other != item {
            guard let theirs = choices[other], theirs.isOn else { continue }
            if choice.combo.values.contains(where: { a in theirs.combo.values.contains { a.overlaps($0) } }) {
                return String(localized: "和“\(other.title)”用了相同的按键，请换一组。")
            }
        }
        let own = Set(Item.allCases.flatMap { combo(of: $0)?.values ?? [] })
        for key in choice.combo.values where !own.contains(key) {
            if let owner = HotKeyCenter.shared.conflict(for: key, excluding: nil)?.owner {
                return String(localized: "已用于“\(owner)”，请换一组。")
            }
            if !HotKeyCenter.shared.isAvailable(key) {
                return String(localized: "已被系统或其他应用占用，请换一组。")
            }
        }
        return nil
    }

    var hasIssue: Bool { Item.allCases.contains { issue(for: $0) != nil } }

    /// 让选择生效。返回 true 表示接下来要去填 AI 接口。
    func apply() -> Bool {
        // 先全部撤掉再登记，互换两项的按键时才不会撞上对方还没放开的旧按键。
        for item in Item.allCases where combo(of: item) != nil && combo(of: item) != newCombo(of: item) {
            setCombo(nil, of: item)
        }
        for item in Item.allCases where combo(of: item) != newCombo(of: item) {
            setCombo(newCombo(of: item), of: item)
        }
        stores.clipboard.setPaused(choices[.clipboard]?.isOn != true)
        if stores.inputDevices.settings.showsClickFeedback != showsClickRing {
            stores.inputDevices.change { $0.showsClickFeedback = showsClickRing }
        }
        if LoginItem.shared.isOn != opensAtLogin { LoginItem.shared.set(opensAtLogin) }
        return choices[.translate]?.isOn == true && !AISettings.shared.isConfigured
    }

    private func newCombo(of item: Item) -> ShortcutBindings? {
        choices[item].flatMap { $0.isOn ? $0.combo : nil }
    }

    private func combo(of item: Item) -> ShortcutBindings? {
        switch item {
        case .screenshot: stores.screenshot.combo
        case .clipboard: stores.clipboard.combo
        case .translate: AISettings.shared.translateCommand?.combo
        }
    }

    private func setCombo(_ combo: ShortcutBindings?, of item: Item) {
        switch item {
        case .screenshot: stores.screenshot.setCombo(combo)
        case .clipboard: stores.clipboard.setCombo(combo)
        case .translate: stores.textAI.setCombo(combo, for: AICommand.translateID)
        }
    }
}

extension Welcome.Item {
    /// ⌃⌥ 开头的组合很少有软件用，单手也按得到。
    var recommended: ShortcutBindings {
        let key = switch self {
        case .screenshot: kVK_ANSI_A
        case .clipboard: kVK_ANSI_V
        case .translate: kVK_ANSI_T
        }
        return ShortcutBindings([KeyCombo(keyCode: UInt32(key), modifiers: UInt32(controlKey | optionKey))])!
    }

    var title: String {
        switch self {
        case .screenshot: String(localized: "截图")
        case .clipboard: String(localized: "剪贴板历史")
        case .translate: String(localized: "翻译选中的文字")
        }
    }

    var detail: LocalizedStringKey {
        switch self {
        case .screenshot: "定格画面，可以画箭头、打码、贴在屏幕上"
        case .clipboard: "勾上后开始记录你复制的内容，只存在本机"
        case .translate: "要先填自己的 AI 接口，点“开始使用”后会带你去填"
        }
    }

    var systemImage: String {
        switch self {
        case .screenshot: "camera.viewfinder"
        case .clipboard: "list.clipboard"
        case .translate: "character.bubble"
        }
    }
}

struct WelcomeView: View {
    @Bindable var model: Welcome
    let onFinish: () -> Void
    let onSkip: () -> Void

    @State private var accessibility = KeySender.isTrusted
    @State private var screenRecording = CGPreflightScreenCaptureAccess()

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("欢迎使用 Penknife").font(.title2.weight(.semibold))
                Text("它待在菜单栏里，按快捷键时才出现。").font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 16)

            Form {
                Section("推荐的快捷键，点一下可以改") {
                    ForEach(Welcome.Item.allCases, id: \.self) { row($0) }
                }
                Section("这些功能需要的授权") {
                    permission(
                        "辅助功能", "替你粘贴、读取选中的文字", systemImage: "accessibility", allowed: accessibility
                    ) {
                        KeySender.promptForTrust()
                        KeySender.openAccessibilitySettings()
                    }
                    permission(
                        "屏幕录制", "截图要用，允许后需要重新打开 Penknife",
                        systemImage: "rectangle.dashed.badge.record", allowed: screenRecording
                    ) {
                        CGRequestScreenCaptureAccess()
                        KeySender.openScreenRecordingSettings()
                    }
                }
                Section("可选") {
                    Toggle("开机时自动打开", isOn: $model.opensAtLogin)
                    Toggle("点击鼠标时显示光圈", isOn: $model.showsClickRing)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            HStack {
                Spacer()
                Button("先跳过", action: onSkip)
                Button("开始使用", action: onFinish)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.hasIssue)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        // 用户在系统设置里点了允许，系统不会通知应用。只在这一页开着的时候每秒看一眼。
        .task {
            while !Task.isCancelled {
                accessibility = KeySender.isTrusted
                screenRecording = CGPreflightScreenCaptureAccess()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            ShortcutRecorder.shared.stop()
        }
    }

    private func row(_ item: Welcome.Item) -> some View {
        HStack(spacing: 12) {
            Toggle(item.title, isOn: Binding(
                get: { model.choices[item]?.isOn == true }, set: { model.choices[item]?.isOn = $0 }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            Image(systemName: item.systemImage).font(.title3).foregroundStyle(.secondary).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                if let issue = model.issue(for: item) {
                    Text(issue).font(.callout).foregroundStyle(.orange)
                } else {
                    Text(item.detail).font(.callout).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            ShortcutRecorderButton(
                id: "welcome.\(item)", combo: model.choices[item]?.combo, registration: nil
            ) { combo in
                // 清掉按键等于不要这一项，按键恢复成推荐的，想要时再勾上就行。
                model.choices[item] = Welcome.Choice(isOn: combo != nil, combo: combo ?? item.recommended)
            }
        }
    }

    private func permission(
        _ title: LocalizedStringKey, _ detail: LocalizedStringKey, systemImage: String, allowed: Bool,
        request: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage).font(.title3).foregroundStyle(.secondary).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if allowed {
                Label("已授权", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("去授权", action: request)
            }
        }
    }
}
