import AppKit
import SwiftUI

/// "快捷键打开应用"的设置页：自动列出本机已安装的应用，每行可以绑定多个快捷键和手势。
struct AppLauncherView: View {
    let store: AppLauncherStore
    @State private var searchText = ""

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if filtered.isEmpty {
                ContentUnavailableView.search(text: searchText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
        }
        // 每次打开这一页都重新扫描，新装的应用会自动出现。
        .onAppear {
            store.refreshInstalledApps()
            store.refreshSystemStatus()
        }
        // 用户去系统设置里授权或改快捷键后切回来，这里重新读一次状态。
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            store.refreshSystemStatus()
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("快捷键打开应用").font(.title3.weight(.semibold))
                Text("在任何地方按下快捷键：应用没开就启动，开着就切到最前面；已经在最前面时再按一次就隐藏。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            TextField("搜索应用", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
        }
        .padding(16)
    }

    private var list: some View {
        List {
            if !assigned.isEmpty {
                Section("已设置快捷键") {
                    ForEach(assigned) { row(for: $0) }
                }
            }
            if !unassignedSystemFunctions.isEmpty {
                Section("系统功能") {
                    ForEach(unassignedSystemFunctions) { row(for: $0) }
                }
            }
            if !unassignedApps.isEmpty {
                Section("应用") {
                    ForEach(unassignedApps) { row(for: $0) }
                }
            }
        }
        .listStyle(.inset)
    }

    private func row(for entry: AppEntry) -> some View {
        AppEntryRow(
            entry: entry,
            registration: store.registrations[entry.id],
            systemHint: systemHint(for: entry),
            onChange: { store.setCombo($0, for: entry.id) }
        )
    }

    private var filtered: [AppEntry] {
        store.entries.matching(searchText)
    }

    private var assigned: [AppEntry] { filtered.filter { $0.combo != nil } }
    private var unassignedSystemFunctions: [AppEntry] {
        filtered.filter { $0.combo == nil && $0.systemFunction != nil }
    }
    private var unassignedApps: [AppEntry] {
        filtered.filter { $0.combo == nil && $0.systemFunction == nil }
    }

    /// 系统功能那一行名称下面的说明：缺什么条件就提示什么，都齐了就说明它会怎么做。
    private func systemHint(for entry: AppEntry) -> SystemHint? {
        guard entry.systemFunction == .clipboardHistory else { return nil }
        guard let spotlight = store.spotlightShortcut else {
            return SystemHint(
                text: "粘贴板历史在系统搜索框“聚焦”里。需要先在“键盘 › 键盘快捷键 › 聚焦”里打开“显示聚焦搜索”。",
                isWarning: true,
                buttonTitle: "打开键盘设置",
                action: KeySender.openKeyboardSettings
            )
        }
        guard store.accessibilityGranted else {
            return SystemHint(
                text: "Penknife 要替你按键才能打开它，需要在“隐私与安全性 › 辅助功能”里给 Penknife 授权。",
                isWarning: true,
                buttonTitle: "去授权",
                action: {
                    KeySender.promptForTrust()
                    KeySender.openAccessibilitySettings()
                }
            )
        }
        let second = AppLauncherStore.clipboardKeyInSpotlight.displayString
        return SystemHint(
            text: "按下后，Penknife 替你按 \(spotlight.displayString) 打开聚焦，再按 \(second) 切到剪贴板历史；再按一次收起。",
            isWarning: false,
            buttonTitle: nil,
            action: {}
        )
    }
}

/// 系统功能那一行的说明文字，以及缺条件时带的一个按钮。
struct SystemHint {
    let text: LocalizedStringKey
    let isWarning: Bool
    let buttonTitle: LocalizedStringKey?
    let action: @MainActor () -> Void
}

private struct AppEntryRow: View {
    let entry: AppEntry
    let registration: HotKeyCenter.Registration?
    let systemHint: SystemHint?
    let onChange: (ShortcutBindings?) -> Void

    var body: some View {
        HStack(spacing: 12) {
            icon.frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                if let systemHint {
                    HStack(spacing: 6) {
                        Text(systemHint.text)
                            .font(.callout)
                            .foregroundStyle(systemHint.isWarning ? .orange : .secondary)
                        if let buttonTitle = systemHint.buttonTitle {
                            Button(buttonTitle, action: systemHint.action)
                                .controlSize(.small)
                        }
                    }
                }
            }

            Spacer()

            ShortcutRecorderButton(
                id: "appLauncher." + entry.id, combo: entry.combo,
                registration: registration, onChange: onChange
            )
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var icon: some View {
        if let systemFunction = entry.systemFunction {
            Image(systemName: systemFunction.symbolName)
                .font(.title2)
                .foregroundStyle(.secondary)
        } else {
            Image(nsImage: NSWorkspace.shared.icon(forFile: entry.path)).resizable()
        }
    }
}
