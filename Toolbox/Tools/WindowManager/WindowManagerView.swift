import AppKit
import SwiftUI

/// "窗口管理"的设置页：授权状态，加每个动作一行（名称 + 录制快捷键）。
struct WindowManagerView: View {
    let store: WindowManagerStore

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form {
                Section {
                    LabeledContent("辅助功能授权") {
                        HStack(spacing: 8) {
                            if store.accessibilityGranted {
                                Label("已授权", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            } else {
                                Text("未授权。没有它挪不了别的应用的窗口。")
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .foregroundStyle(.orange)
                                Button("去授权", action: store.requestPermission)
                            }
                        }
                    }
                }

                Section("动作和快捷键") {
                    ForEach(WindowAction.allCases) { action in
                        row(for: action)
                    }
                }

                Section("说明") {
                    tip("动作作用在当前最前面的那个窗口上，窗口在哪块显示器，就在哪块显示器上摆。")
                    tip("摆放时会避开菜单栏和程序坞。")
                    tip("大小固定的窗口（例如系统设置）只会被挪动，不会被拉伸。")
                    tip("默认不预设任何快捷键，免得和你已经装的其他工具抢键。")
                }
            }
            .formStyle(.grouped)
        }
        .onAppear { store.refreshPermission() }
        // 用户去系统设置里授权后切回来，这里重新读一次状态。
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            store.refreshPermission()
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("窗口管理").font(.title3.weight(.semibold))
                Text("用快捷键把当前窗口摆到左半屏、右半屏、铺满，或者挪到另一块显示器。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
    }

    private func row(for action: WindowAction) -> some View {
        HStack(spacing: 12) {
            Image(systemName: action.systemImage)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(action.title)
                Text(action.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            ShortcutRecorderButton(
                id: "windowManager." + action.rawValue,
                combo: store.combos[action],
                registration: store.registrations[action],
                onChange: { store.setCombo($0, for: action) }
            )
        }
        .padding(.vertical, 2)
    }

    private func tip(_ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "·").foregroundStyle(.secondary)
            Text(text)
        }
    }
}
