import AppKit
import SwiftUI

/// "截图"的设置页。
struct ScreenshotView: View {
    let store: ScreenshotStore

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form {
                Section {
                    LabeledContent("截图快捷键") {
                        ShortcutRecorderButton(
                            id: "screenshot.capture", combo: store.combo,
                            registration: store.registration, onChange: store.setCombo
                        )
                    }
                    LabeledContent("屏幕录制授权") {
                        HStack(spacing: 8) {
                            if store.screenRecordingGranted {
                                Label("已授权", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            } else {
                                Text("未授权。授权后要退出并重新打开 Penknife 才生效。")
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .foregroundStyle(.orange)
                                Button("去授权", action: store.requestPermission)
                            }
                        }
                    }
                    LabeledContent("自动框选窗口内的区域") {
                        HStack(spacing: 8) {
                            if store.elementDetectionAvailable {
                                Label("已开启", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            } else {
                                Text("授权后可识别更多控件。未授权时仍可框选窗口和图中的清晰矩形。")
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .foregroundStyle(.orange)
                                Button("去授权") {
                                    KeySender.promptForTrust()
                                    KeySender.openAccessibilitySettings()
                                }
                            }
                        }
                    }
                    LabeledContent("保存位置") {
                        HStack(spacing: 8) {
                            Text("\(ScreenshotStore.saveLocation)（自动选 PNG 或 JPEG，哪个小用哪个）").foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("在访达中显示", action: store.revealSaveDirectory)
                        }
                    }
                }

                Section("发到 AI 对话") {
                    Text("截图后按回车，会切到你最近用过的 AI 软件，把图贴进输入框，不会自动发送。终端里要正开着 Claude Code 或 Codex。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if store.chat.installed.isEmpty {
                        Text("没有找到能用的软件。支持 Claude、ChatGPT、Codex、Orca 和常见的终端。")
                    }
                    ForEach(store.chat.installed) { app in
                        Toggle(app.name, isOn: Binding(
                            get: { !store.chat.turnedOff.contains(app.id) },
                            set: { store.setChatApp(app.id, isOn: $0) }
                        ))
                    }
                }

                Section("怎么用") {
                    tip("1", "按下快捷键，画面就会定格。移动鼠标时，悬浮提示和菜单也会留在图里。点一下选中蓝框内的区域，滚动滚轮可扩大或缩小范围，也可以直接拖动框选。按 Esc 或点右键取消。")
                    tip("2", "松开鼠标后，截下的图留在原位不动，旁边出现一条按钮：复制、贴图、保存、取消。也可以直接按 C、T、S、Esc。")
                    tip("3", "按钮条上还可以：在图上画箭头、画方框、打码（之后复制、保存、贴图都带着标注），箭头和方框的颜色、粗细可以选，选过会记住；画好的方框和箭头，按住它的线可以拖动挪位置；提取图里的文字；把图发给 AI 提问。")
                    tip("4", "选贴图后，图就停在原位，浮在所有窗口上面：拖动可以移动，滚轮缩放，按住 ⌥ 滚轮调透明度，双击关闭（或先点一下再按 Esc）；右键可以复制、保存、画箭头、画方框、打码、换颜色和粗细。")
                    tip("5", "框选时鼠标旁边会显示所指位置的颜色值，按 C 复制它并退出。")
                }

                Section {
                    Button("现在截一张试试", systemImage: "camera.viewfinder", action: store.startCapture)
                }
            }
            .formStyle(.grouped)
        }
        .onAppear {
            store.refreshPermission()
            store.chat.refreshInstalled()
        }
        // 用户去系统设置里授权后切回来，这里重新读一次状态。
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            store.refreshPermission()
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("截图").font(.title3.weight(.semibold))
                Text("按快捷键框选一块区域，然后选择：复制到剪贴板、贴在屏幕上，或保存成文件。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
    }

    private func tip(_ number: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(number).foregroundStyle(.secondary).monospacedDigit()
            Text(text)
        }
    }
}
