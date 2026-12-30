import AppKit
import SwiftUI

/// "剪贴板历史"的设置页。
struct ClipboardView: View {
    let store: ClipboardStore
    @State private var confirmingClear = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form {
                Section {
                    LabeledContent("呼出快捷键") {
                        ShortcutRecorderButton(
                            id: "clipboard.show", combo: store.combo,
                            registration: store.registration, onChange: store.setCombo
                        )
                    }
                    Toggle("暂停记录", isOn: Binding(get: { store.isPaused }, set: store.setPaused))
                }

                Section("授权") {
                    LabeledContent("读剪贴板") {
                        readAccessStatus
                    }
                    LabeledContent("辅助功能（替你按 ⌘V 粘贴）") {
                        HStack(spacing: 8) {
                            if store.accessibilityGranted {
                                Label("已授权", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            } else {
                                Text("未授权。选中条目后只会放进剪贴板，要自己按 ⌘V。")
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
                }

                Section("历史") {
                    LabeledContent("已记录") {
                        Text("文字 \(textCount) 条（最多 \(ClipboardStore.maxTextItems)），图片 \(imageCount) 张（最多 \(ClipboardStore.maxImageItems)）")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("现在打开列表", systemImage: "list.clipboard", action: store.togglePanel)
                        Spacer()
                        Button("清空历史…", role: .destructive) { confirmingClear = true }
                            .disabled(store.items.isEmpty)
                    }
                }

                Section("怎么用") {
                    tip("1", "照常复制。Penknife 会把复制过的文字和图片记下来，重启后还在。")
                    tip("2", "按呼出快捷键打开列表，默认选中最近的那条。打字可以搜索，↑↓ 选择，回车粘贴到你正在用的应用里。前九条可以按 ⌘1 到 ⌘9 直接粘贴。")
                    tip("3", "常用的内容可以按 ⌘P 置顶：置顶的排在最前面，清理旧记录时不会被删。不要的按 ⌘D 删除。")
                    tip("4", "复制了时间戳、挤在一行的 JSON、Base64、网址编码、JWT 这类内容时，那一条旁边会多出转换按钮，点一下得到转换结果。")
                    tip("5", "右键一条文字，可以让 AI 翻译、总结它。")
                    tip("6", "不记录的内容：在访达里复制的文件；密码管理器声明不要记录的内容；超过 20 万字的文字。")
                }
            }
            .formStyle(.grouped)
        }
        .onAppear { store.refreshStatus() }
        // 用户去系统设置里改了授权后切回来，这里重新读一次状态。
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            store.refreshStatus()
        }
        .confirmationDialog("清空剪贴板历史？", isPresented: $confirmingClear) {
            Button("清空，但保留置顶的", role: .destructive) { store.clear(keepPinned: true) }
            Button("全部清空", role: .destructive) { store.clear(keepPinned: false) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清掉的记录不能恢复。系统剪贴板里当前的内容不受影响。")
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("剪贴板历史").font(.title3.weight(.semibold))
                Text("记下你复制过的文字和图片。按快捷键呼出列表，选一条粘贴出去。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
    }

    @ViewBuilder private var readAccessStatus: some View {
        switch store.readAccess {
        case .alwaysAllow:
            Label("已设为始终允许", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .ask, .alwaysDeny:
            VStack(alignment: .trailing, spacing: 6) {
                Text(
                    store.readAccess == .alwaysDeny
                        ? "系统现在设的是始终拒绝，Penknife 读不到你复制的内容，历史记不下来。"
                        : "系统规定，程序自己去读剪贴板要先问你。不改的话，每次记录都可能被询问或被拒绝。"
                )
                .font(.callout)
                .foregroundStyle(.orange)
                .multilineTextAlignment(.trailing)
                Text("请在 系统设置 › 隐私与安全性 里，找到管理“从其他应用粘贴”或“剪贴板”之类的那一项（确切名称以你的系统为准），把 Penknife 设成始终允许。Penknife 要先读过一次剪贴板，才会出现在那个列表里。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                Button("打开隐私与安全性设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }

    private var textCount: Int { store.items.filter { $0.kind == .text }.count }
    private var imageCount: Int { store.items.filter { $0.kind == .image }.count }

    private func tip(_ number: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(number).foregroundStyle(.secondary).monospacedDigit()
            Text(text)
        }
    }
}
