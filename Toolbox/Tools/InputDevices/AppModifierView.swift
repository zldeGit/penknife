import AppKit
import SwiftUI

/// “按应用改修饰键”：一张应用清单，每行选一种改法；下面是对哪几把键盘生效。
struct AppModifierView: View {
    let store: InputDevicesStore

    @State private var choosingApp = false

    private var rules: KeyboardSwapRules { store.settings.swap }

    var body: some View {
        Section {
            ForEach(rules.apps) { rule in
                AppModifierRow(
                    rule: rule,
                    onChange: { edit in store.change { $0.swap.edit(rule.id, edit) } },
                    onRemove: { store.change { $0.swap.remove(rule.id) } }
                )
            }
            Button("添加应用…", systemImage: "plus") { choosingApp = true }
                .popover(isPresented: $choosingApp, arrowEdge: .bottom) {
                    AppPicker(excluded: Set(rules.apps.map(\.appID))) { app in
                        choosingApp = false
                        guard let id = app.bundleIdentifier else { return }
                        store.change { $0.swap.add(AppModifierRule(appID: id, name: app.name)) }
                    }
                }
            if store.hasKarabinerKeyboard, !rules.apps.isEmpty {
                warning("检测到 Karabiner 虚拟键盘。如改键不生效，请检查 Karabiner 是否接管了键盘。")
            }
        } header: {
            Text("按应用改修饰键")
        } footer: {
            Text("应用在最前面时才改，切走就恢复原样。适合远程桌面、虚拟机这类按键习惯和 Mac 不一样的应用。")
        }

        if !rules.apps.isEmpty {
            Section {
                if store.keyboards.isEmpty {
                    Text("暂未检测到键盘，连接后会自动显示。").foregroundStyle(.secondary)
                }
                ForEach(store.keyboards) { keyboard in
                    Toggle(name(of: keyboard), isOn: Binding(
                        get: { store.settings.swap[keyboard] },
                        set: { isOn in store.change { $0.swap[keyboard] = isOn } }
                    ))
                    .toggleStyle(.switch)
                    if store.failedKeyboardIDs.contains(keyboard.id) {
                        warning("未能更新这把键盘的改键设置，请重新连接这把键盘后再试。")
                    }
                }
            } header: {
                HStack {
                    Text("对这些键盘生效")
                    Spacer()
                    Text("已连接 \(store.keyboards.count) 把键盘").foregroundStyle(.secondary)
                }
            } footer: {
                Text("上面所有应用共用这一份。每把键盘的开关会单独保存，重连后继续生效。")
            }
        }
    }

    private func warning(_ text: LocalizedStringKey) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
    }

    private func name(of keyboard: KeyboardDevice) -> String {
        let sameName = store.keyboards.filter { $0.name == keyboard.name }
        guard sameName.count > 1, let index = sameName.firstIndex(of: keyboard) else { return keyboard.name }
        return String(localized: "\(keyboard.name)（\(index + 1)）")
    }
}

/// 一个应用：图标、名字、改法、删除。选“自定义”时下面多出四个键各自的选择。
struct AppModifierRow: View {
    let rule: AppModifierRule
    let onChange: ((inout AppModifierRule) -> Void) -> Void
    let onRemove: () -> Void

    var body: some View {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: rule.appID)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if let url {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 24, height: 24)
                } else {
                    Image(systemName: "app.dashed").font(.title3).foregroundStyle(.secondary).frame(width: 24)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(url.map { AppEntry(appURL: $0).name } ?? rule.name)
                    if url == nil { Text("这台电脑上没有安装").font(.callout).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 8)
                Picker("改法", selection: Binding(
                    get: { rule.kind }, set: { kind in onChange { $0.change(to: kind) } }
                )) {
                    ForEach(AppModifierRule.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Button(action: onRemove) { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("从清单里删除")
            }
            if rule.kind == .custom {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    ForEach(ShortcutModifier.allCases, id: \.self) { key in
                        GridRow {
                            Text(key.title)
                            Text("当作").foregroundStyle(.secondary)
                            Picker(key.title, selection: Binding(
                                get: { rule.mapping[key] }, set: { target in onChange { $0.setCustom(key, to: target) } }
                            )) {
                                ForEach(ShortcutModifier.allCases, id: \.self) { target in
                                    if target == key { Text("\(target.title)（不变）").tag(target) }
                                    else { Text(target.title).tag(target) }
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                    }
                }
                .padding(.leading, 34)
            }
        }
        .padding(.vertical, 2)
    }
}

extension AppModifierRule.Kind {
    var title: String {
        switch self {
        case .optionCommand: String(localized: "Option 和 Command 互换")
        case .controlCommand: String(localized: "Control 和 Command 互换")
        case .custom: String(localized: "自定义")
        }
    }
}

/// 从已安装的应用里选一个。打开时才扫描，不常驻。
struct AppPicker: View {
    let excluded: Set<String>
    let onPick: (AppEntry) -> Void

    @State private var apps: [AppEntry] = []
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            TextField("搜索应用", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .padding(10)
            List(apps.matching(searchText)) { app in
                Button { onPick(app) } label: {
                    HStack(spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 20, height: 20)
                        Text(app.name)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 280, height: 340)
        .onAppear {
            apps = InstalledApps.scan()
                .filter { app in app.bundleIdentifier.map { !excluded.contains($0) } ?? false }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            searchFocused = true
        }
    }
}
