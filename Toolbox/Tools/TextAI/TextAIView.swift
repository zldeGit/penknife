import AppKit
import SwiftUI

/// “AI 助手”的设置页：填接口、管指令清单、给指令录快捷键。
struct TextAIView: View {
    let store: TextAIStore

    /// 密钥输入框里正在输入的内容。只在点“保存”之前存在，存进钥匙串后马上清空。
    @State private var keyInput = ""
    /// 点“保存”或“清除”之后显示的一句结果。
    @State private var keyMessage: String?

    private var settings: AISettings { AISettings.shared }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form {
                connectionSection
                commandsSection
                usageSection
            }
            .formStyle(.grouped)
        }
        .onAppear { store.refreshPermission() }
        // 用户去系统设置里授权后切回来，这里重新读一次状态。
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            store.refreshPermission()
        }
        .onDisappear { store.flushPendingSave() }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("AI 助手").font(.title3.weight(.semibold))
                Text("在任何软件里选中文字，按快捷键，让 AI 翻译、润色、解释或总结。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
    }

    // MARK: - 接口设置

    private var connectionSection: some View {
        Section("接口设置") {
            TextField(
                "接口地址",
                text: Binding(get: { settings.baseURL }, set: { store.setBaseURL($0) }),
                prompt: Text("服务商给的接口地址，通常以 /v1 结尾")
            )
            TextField(
                "模型",
                text: Binding(get: { settings.model }, set: { store.setModel($0) }),
                prompt: Text("服务商给的模型名，照原样填")
            )
            Picker(
                "思考等级",
                selection: Binding(get: { settings.reasoningEffort }, set: { store.setReasoningEffort($0) })
            ) {
                ForEach(AISettings.reasoningOptions, id: \.value) { option in
                    Text(option.title).tag(option.value)
                }
            }
            .help("让 AI 回答前“想”多久。想得越久通常答得越细，但更慢、更贵。哪几档能用取决于模型，不接受时会自动不带这个设置并提示。")
            LabeledContent("密钥") {
                HStack(spacing: 8) {
                    SecureField("粘贴密钥后点保存", text: $keyInput)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                    Button("保存", action: saveKey)
                        .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if settings.hasAPIKey {
                        Button("清除密钥", role: .destructive, action: clearKey)
                    }
                }
            }
            LabeledContent("密钥状态") {
                HStack(spacing: 8) {
                    if settings.hasAPIKey {
                        Label("已保存到钥匙串", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Text("未设置").foregroundStyle(.orange)
                    }
                    if let keyMessage {
                        Text(keyMessage).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            LabeledContent("测试") {
                HStack(spacing: 8) {
                    if store.isTesting {
                        ProgressView().controlSize(.small)
                    }
                    Button(store.isTesting ? "正在测试…" : "测试连接", action: store.testConnection)
                        .disabled(store.isTesting)
                }
            }
            if let result = store.testResult {
                testResultRow(result)
                if let note = store.testNote {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("密钥存在系统的钥匙串里，不在工程文件和设置文件里，保存后这里也不会再显示它。")
                Text("接口按 OpenAI 的格式调用。地址是 http:// 开头的（不加密的）可能被系统拦截，报错时会显示原因。")
                Text("使用时，选中的文字、复制的内容和截图会发给你在这里填的这个服务。")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func testResultRow(_ result: TextAIStore.TestResult) -> some View {
        switch result {
        case .success(let answer):
            Label("接口正常。AI 回答的是：\(shortened(answer))", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .textSelection(.enabled)
        case .failure(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }

    private func shortened(_ text: String) -> String {
        text.count > 200 ? String(text.prefix(200)) + "…" : text
    }

    private func saveKey() {
        let saved = store.saveAPIKey(keyInput)
        // 不管成没成功都清空输入框，密钥不在界面上多留。
        keyInput = ""
        keyMessage = saved ? nil : String(localized: "没有存进钥匙串，请再试一次。")
    }

    private func clearKey() {
        store.clearAPIKey()
        keyInput = ""
        keyMessage = String(localized: "已从钥匙串里清除。")
    }

    // MARK: - 指令清单

    private var commandsSection: some View {
        Section {
            LabeledContent("辅助功能授权") {
                HStack(spacing: 8) {
                    if store.accessibilityGranted {
                        Label("已授权", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Text("未授权。取选中的文字、替换原文都需要它。")
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(.orange)
                        Button("去授权", action: store.requestPermission)
                    }
                }
            }

            ForEach(store.orderedCommands) { command in
                AICommandRow(
                    command: command,
                    isTranslate: store.isTranslate(command.id),
                    registration: store.registrations[command.id],
                    onNameChange: { store.setName($0, for: command.id) },
                    onPromptChange: { store.setPrompt($0, for: command.id) },
                    onComboChange: { store.setCombo($0, for: command.id) },
                    onDelete: { store.delete(command.id) }
                )
            }

            HStack(spacing: 8) {
                Button("添加指令", systemImage: "plus", action: store.addCommand)
                Button("恢复预置指令", action: store.restorePresets)
                    .help("把删掉的预置指令（润色、解释、总结）补回来，不会动你改过的。")
                Spacer()
            }
        } header: {
            Text("指令清单")
        } footer: {
            Text("点快捷键旁的「＋」可为同一条指令添加其他快捷键、鼠标侧键或三指轻点。选中的文字会随指令一起发给 AI。")
        }
    }

    // MARK: - 怎么用

    private var usageSection: some View {
        Section("怎么用") {
            tip("1", "在任何软件里选中一段文字，按某条指令的快捷键。没有选中时，处理你刚复制的文字或图片；复制的文字超过 3000 字，会先让你确认。")
            tip("2", "回答出现在旁边的小窗口里。可以复制，也可以点“替换原文”或按 ⌘回车，把选中的文字换成回答。点小窗口外面或按 Esc 关闭，点图钉可以留住它。")
            tip("3", "误关了不要紧：没选中文字、也没复制新东西时再按一次快捷键，会重新打开上次的回答。每条指令记住最近 5 次，同样的内容不会重复请求；想重新问，点小窗口右上角的箭头。")
            tip("4", "这些指令在截图的“问 AI”和剪贴板历史里也能用，不用另外设置。")
        }
    }

    private func tip(_ number: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(number).foregroundStyle(.secondary).monospacedDigit()
            Text(text)
        }
    }
}

/// 指令清单里的一行：名称、快捷键、删除按钮，下面是交给 AI 的要求。
private struct AICommandRow: View {
    let command: AICommand
    let isTranslate: Bool
    let registration: HotKeyCenter.Registration?
    let onNameChange: (String) -> Void
    let onPromptChange: (String) -> Void
    let onComboChange: (ShortcutBindings?) -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if isTranslate {
                    // “翻译”是固定的一条：名字不能改，也不能删。
                    Text(command.name).fontWeight(.medium)
                } else {
                    TextField("名称", text: Binding(get: { command.name }, set: { onNameChange($0) }))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                }

                Spacer()

                ShortcutRecorderButton(
                    id: "textAI." + command.id.uuidString, combo: command.combo,
                    registration: registration, onChange: onComboChange
                )

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("删除这条指令")
                // “翻译”不能删。按钮隐藏但保留位置，各行的快捷键按钮才能对齐。
                .opacity(isTranslate ? 0 : 1)
                .disabled(isTranslate)
            }

            TextField(
                "要求",
                text: Binding(get: { command.prompt }, set: { onPromptChange($0) }),
                prompt: Text("交给 AI 的要求，例如：把下面的文字改成正式的邮件语气"),
                axis: .vertical
            )
            .labelsHidden()
            .lineLimit(2...6)
            .textFieldStyle(.roundedBorder)

            if isTranslate {
                Text("默认行为：选中的是中文就译成英文，其他语言译成中文。想换成别的规则，直接改上面这句话。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
