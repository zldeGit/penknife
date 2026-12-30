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
        .onAppear { store.refreshInstalledApps() }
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
            if !unassigned.isEmpty {
                Section("应用") {
                    ForEach(unassigned) { row(for: $0) }
                }
            }
        }
        .listStyle(.inset)
    }

    private func row(for entry: AppEntry) -> some View {
        AppEntryRow(
            entry: entry,
            registration: store.registrations[entry.id],
            onChange: { store.setCombo($0, for: entry.id) }
        )
    }

    private var filtered: [AppEntry] {
        store.entries.matching(searchText)
    }

    private var assigned: [AppEntry] { filtered.filter { $0.combo != nil } }
    private var unassigned: [AppEntry] { filtered.filter { $0.combo == nil } }
}

private struct AppEntryRow: View {
    let entry: AppEntry
    let registration: HotKeyCenter.Registration?
    let onChange: (ShortcutBindings?) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: entry.path)).resizable().frame(width: 28, height: 28)
            Text(entry.name)
            Spacer()

            ShortcutRecorderButton(
                id: "appLauncher." + entry.id, combo: entry.combo,
                registration: registration, onChange: onChange
            )
        }
        .padding(.vertical, 2)
    }
}
