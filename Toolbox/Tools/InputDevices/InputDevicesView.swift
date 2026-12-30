import AppKit
import SwiftUI

/// "键盘与鼠标"的设置页。
struct InputDevicesView: View {
    let store: InputDevicesStore

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("键盘与鼠标").font(.title3.weight(.semibold))
                    Text("触控板防误触、点击反馈、滚轮反向、按应用改修饰键和显示按键。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(16)
            Divider()
            Form {
                if !store.accessibilityGranted {
                    Section {
                        HStack {
                            warning("触控板防误触、滚轮反向和显示按键需要辅助功能授权。")
                            Spacer()
                            Button("去授权") {
                                KeySender.promptForTrust()
                                KeySender.openAccessibilitySettings()
                            }
                        }
                    }
                }
                TrackpadGuardView(
                    settings: Binding(
                        get: { store.guardSettings },
                        set: { value in store.changeGuard { $0 = value } }
                    ),
                    trackpads: store.trackpads, issue: store.guardIssue, count: store.guardCount,
                    lastResult: store.guardResult, blockedClicks: store.blockedClicks
                )
                Section("鼠标点击") {
                    Toggle(isOn: bind(\.showsClickFeedback)) {
                        Text("点击反馈 · 轻轻收紧")
                        Text("按下时光圈轻轻收紧，按住时保持显示，松开后淡出。")
                    }
                    .toggleStyle(.switch)
                    if store.clickFeedbackUnavailable {
                        warning("无法监听鼠标点击，请检查 Penknife 的辅助功能权限后再试。")
                    }
                }
                scrollSection
                AppModifierView(store: store)
                keystrokeSection
            }
            .formStyle(.grouped)
        }
        .onAppear { store.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            store.refresh()
        }
    }

    private var scrollSection: some View {
        Section("鼠标滚轮") {
            Toggle("滚轮反向（触控板不变）", isOn: bind(\.reversesScroll))
            if store.settings.reversesScroll {
                if store.scrollReverserIsRunning {
                    warning("Scroll Reverser 还开着，两边同时反向会抵消，请先退出它。")
                }
                Toggle("横向滚动也反向", isOn: bind(\.reversesHorizontal))
                Toggle("远程控制软件发来的滚动也反向（例如 UU 远程）", isOn: bind(\.reversesSoftwareScroll))
            }
        }
    }

    private var keystrokeSection: some View {
        Section("显示按键") {
            Toggle("把按下的键显示在屏幕下方", isOn: Binding(
                get: { store.isShowingKeystrokes }, set: { _ in store.toggleKeystrokes() }
            ))
            Toggle(isOn: bind(\.showsAllKeys)) {
                Text("普通打字也显示")
                Text("关着时只显示组合键和回车、方向键等。打开后打的每个字都会显示，输密码前请先关掉。")
            }
            LabeledContent("开关快捷键") {
                ShortcutRecorderButton(
                    id: "inputDevices.keystrokes", combo: store.settings.keystrokeCombo,
                    registration: store.registration,
                    onChange: { combo in store.change { $0.keystrokeCombo = combo } }
                )
            }
        }
    }

    private func warning(_ text: LocalizedStringKey) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.orange)
    }

    private func bind(_ path: WritableKeyPath<InputDevicesStore.Settings, Bool>) -> Binding<Bool> {
        Binding(get: { store.settings[keyPath: path] }, set: { value in store.change { $0[keyPath: path] = value } })
    }
}
