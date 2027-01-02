import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

/// 录制快捷键：用户点了某个"录制"按钮后，把接下来在 Penknife 窗口里按下的第一组有效按键记下来。
/// 各个工具共用这一个，所以同一时间只会有一处在录制。
@MainActor
@Observable
final class ShortcutRecorder {
    static let shared = ShortcutRecorder()

    /// 录制的结果。
    enum Result {
        /// 录到了一组新的键。
        case set(KeyCombo)
        /// 用户按了删除键，要清掉快捷键。
        case clear
    }

    /// 正在录制的是哪一处（各工具自己起的标记）；没有在录制时为 nil。
    private(set) var activeID: String?

    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var onResult: ((Result) -> Void)?

    private init() {}

    func start(id: String, onResult: @escaping (Result) -> Void) {
        stop()
        activeID = id
        self.onResult = onResult
        // 先挂上录制手势回调再暂停热键：如果原本已经在监听触控板，可避免反复启停设备。
        ThreeFingerTapMonitor.shared.setRecorderHandler { [weak self] modifiers in
            self?.finish(with: .set(.threeFingerTap(modifiers: modifiers)))
        }
        // 录制期间让所有已登记的快捷键暂时失效。否则按到已有的组合键会被系统直接拿去执行，
        // 本窗口收不到这次按键，也就没法把它改给别的用途。
        HotKeyCenter.shared.suspend()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .otherMouseDown]) { [weak self] event in
            self?.handle(event)
            return nil
        }
    }

    /// 结束录制，不改动任何快捷键。没在录制时什么都不做。
    func stop() {
        finish(with: nil)
    }

    private func handle(_ event: NSEvent) {
        if event.type == .otherMouseDown {
            if let combo = KeyCombo(event: event) { finish(with: .set(combo)) }
            return
        }
        let plainKey = event.modifierFlags
            .intersection([.command, .option, .control, .shift]).isEmpty

        if plainKey, Int(event.keyCode) == kVK_Escape {
            // 单按 Esc：放弃这次录制。
            finish(with: nil)
        } else if plainKey, Int(event.keyCode) == kVK_Delete {
            // 单按删除键：清掉快捷键。
            finish(with: .clear)
        } else if let combo = KeyCombo(event: event) {
            finish(with: .set(combo))
        } else {
            // 不能当快捷键的按键（例如单按一个字母）：响一声，继续等。
            NSSound.beep()
        }
    }

    private func finish(with result: Result?) {
        guard activeID != nil else { return }
        activeID = nil
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        let callback = onResult
        onResult = nil
        // 先恢复已有的快捷键，再移除录制手势回调，这样没有手势快捷键时才会干净停掉监听；
        // 同时也让接收方重新登记时能马上知道有没有冲突。
        HotKeyCenter.shared.resume()
        ThreeFingerTapMonitor.shared.setRecorderHandler(nil)
        if let result {
            callback?(result)
        }
    }
}

/// 一行对应一个独立触发方式。点已有的按钮替换，点加号追加，清除只影响所在行。
struct ShortcutRecorderButton: View {
    let id: String
    let combo: ShortcutBindings?
    let registration: HotKeyCenter.Registration?
    let onChange: (ShortcutBindings?) -> Void

    /// 冲突时先在弹窗里调整位置。选择有效后才替换原值，点到外面也不会丢掉旧绑定。
    private struct SideEditor {
        let index: Int
        let draft: KeyCombo
        var warning: String?
    }
    @State private var editor: SideEditor?

    private var addID: String { id + ".add" }
    private var adding: Bool { ShortcutRecorder.shared.activeID == addID }
    private var rows: [KeyCombo?] {
        var result: [KeyCombo?] = combo?.values ?? []
        if result.isEmpty || adding || editor?.index == result.count { result.append(nil) }
        return result
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .trailing, spacing: 5) {
                // 改位置、确认新增的绑定时仍是同一行，弹窗不会随 KeyCombo 的变化而关闭。
                ForEach(Array(rows.enumerated()), id: \.offset) { index, value in
                    row(value, index: index)
                }
            }
            if combo != nil {
                Button {
                    toggle(nil, index: combo?.values.count ?? 0, recorderID: addID)
                } label: {
                    Image(systemName: adding ? "minus.circle" : "plus.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(adding ? "取消添加" : "添加快捷键")
                .help(adding ? "取消添加" : "保留已有绑定，再添加一个快捷键、鼠标侧键或三指轻点")
            }
        }
    }

    private func row(_ value: KeyCombo?, index: Int) -> some View {
        let recorderID = value == nil ? addID : id + ".edit.\(index)"
        let recording = ShortcutRecorder.shared.activeID == recorderID
        let displayed = value ?? (editor?.index == index ? editor?.draft : nil)
        let title = recording
            ? String(localized: "按键、侧键或三指轻点…")
            : displayed?.displayString ?? String(localized: "录制快捷键")
        let hasPicker = !recording && displayed?.activeModifiers.isEmpty == false
        return HStack(spacing: 8) {
            if let value, registration?.failed.contains(value) == true {
                Label("已占用", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .help(failureHint(for: value))
            } else if let value, value.needsEventTap,
                      !HotKeyCenter.shared.sideMonitorAvailable {
                if KeySender.isTrusted {
                    Text("未启用")
                        .foregroundStyle(.orange)
                        .help("无法监听这组快捷键，请重新打开 Penknife。")
                } else {
                    Button("需授权") {
                        KeySender.promptForTrust()
                        KeySender.openAccessibilitySettings()
                    }
                    .buttonStyle(.link)
                    .help("区分左右修饰键、识别鼠标按键，都需要“辅助功能”授权。")
                }
            }
            HStack(spacing: 0) {
                Button {
                    toggle(value, index: index, recorderID: recorderID)
                } label: {
                    Text(title)
                        .font(displayed?.isGesture == false && displayed?.mouseButton == nil && !recording ? .body.monospaced() : .body)
                        .foregroundStyle(recording ? Color.accentColor : displayed == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .frame(minWidth: hasPicker ? 116 : 142, minHeight: 23)
                        .contentShape(Rectangle())
                }
                .help("按快捷键、三指轻点，或把鼠标指针放在这个窗口里按中键、侧键，都可配合 ⌘⌥⌃⇧。按 Esc 取消，按删除键清除此项。")
                if let displayed, hasPicker {
                    Divider().frame(height: 15)
                    Button {
                        ShortcutRecorder.shared.stop()
                        editor = SideEditor(index: index, draft: displayed)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(editor?.index == index ? Color.accentColor : .secondary)
                            .frame(width: 25, height: 23)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("设置 \(displayed.displayString) 的修饰键位置")
                    .help("分别设置修饰键使用左侧、右侧或不限")
                }
            }
            .buttonStyle(.plain)
            .background(.background, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary).allowsHitTesting(false))
            .popover(isPresented: Binding(
                get: { editor?.index == index },
                set: { if !$0 && editor?.index == index { editor = nil } }
            )) {
                if let editor, editor.index == index { sidePanel(editor, original: value) }
            }
            if let value {
                Button {
                    editor = nil
                    ShortcutRecorder.shared.stop()
                    onChange(combo?.replacing(value, with: nil))
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("清除 \(value.displayString)")
                .help("仅清除 \(value.displayString)")
            }
        }
    }

    private func sidePanel(_ current: SideEditor, original: KeyCombo?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("修饰键位置").fontWeight(.medium)
                Text(current.draft.displayString).foregroundStyle(.secondary)
                Spacer()
                Button(current.warning == nil ? "完成" : "取消") { editor = nil }
                    .buttonStyle(.link)
            }
            ForEach(current.draft.activeModifiers, id: \.self) { modifier in
                HStack {
                    Text(modifier.title)
                    Spacer()
                    Picker(modifier.title, selection: Binding(
                        get: { current.draft.side(for: modifier) },
                        set: { side in
                            let next = current.draft.withSide(side, for: modifier)
                            apply(next, replacing: original, index: current.index)
                        }
                    )) {
                        ForEach(ModifierSide.allCases, id: \.self) { side in
                            Text(side.title).tag(side)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 180)
                }
            }
            if let warning = current.warning {
                Text("尚未保存。\(warning)")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: 288)
        .padding(14)
    }

    private func toggle(_ original: KeyCombo?, index: Int, recorderID: String) {
        editor = nil
        if ShortcutRecorder.shared.activeID == recorderID {
            ShortcutRecorder.shared.stop()
            return
        }
        ShortcutRecorder.shared.start(id: recorderID) { result in
            switch result {
            case .set(let value):
                // 新增默认不限；重新录制时保留仍然使用的修饰键的位置。
                var candidate = value
                if let original {
                    for modifier in value.activeModifiers where original.activeModifiers.contains(modifier) {
                        candidate = candidate.withSide(original.side(for: modifier), for: modifier)
                    }
                }
                apply(candidate, replacing: original, index: index)
            case .clear:
                if let original { onChange(combo?.replacing(original, with: nil)) }
            }
        }
    }

    private func apply(_ next: KeyCombo, replacing original: KeyCombo?, index: Int) {
        let needsRegistration = next != original || registration?.failed.contains(next) == true
        if needsRegistration, let occupied = conflict(for: next, excluding: original) {
            let owner = occupied.owner ?? String(localized: "其他功能")
            if let free = availableVariant(of: next, excluding: original) {
                let changes = next.activeModifiers.filter { free.side(for: $0) != next.side(for: $0) }
                let hint = changes.map {
                    String(localized: "将 \($0.title) 设为「\(free.side(for: $0).title)」")
                }.joined(separator: String(localized: "，"))
                editor = SideEditor(
                    index: index, draft: next,
                    warning: String(localized: "\(occupied.combo.displayString) 已用于“\(owner)”。可\(hint)。")
                )
            } else {
                Toast.show("\(occupied.combo.displayString) 已用于“\(owner)”。请先改掉那边的，或换一组按键。", seconds: 4)
            }
            return
        }
        if needsRegistration {
            guard HotKeyCenter.shared.prepareForRegistration(next, replacing: original) else {
                editor = nil
                if !next.needsEventTap {
                    Toast.show("这组快捷键已被系统或其他应用占用，已保留原设置。", seconds: 4)
                } else if KeySender.isTrusted {
                    Toast.show("无法监听这组快捷键，已保留原设置。请重新打开 Penknife 再试。", seconds: 4)
                } else {
                    KeySender.promptForTrust()
                    Toast.show("区分左右修饰键、识别鼠标按键，都需要“辅助功能”授权。\n请在 系统设置 › 隐私与安全性 › 辅助功能 里打开 Penknife，再设置一次。", seconds: 5)
                }
                return
            }
            onChange(combo?.replacing(original, with: next) ?? ShortcutBindings([next]))
        }
        if editor?.index == index { editor = SideEditor(index: index, draft: next) }
    }

    /// 启动时就没登记上的绑定：是 Penknife 里另一项占着就说出是哪一项，否则是系统或其他应用。
    private func failureHint(for value: KeyCombo) -> LocalizedStringKey {
        if let owner = HotKeyCenter.shared.conflict(for: value, excluding: nil)?.owner {
            return "已用于“\(owner)”，请改掉其中一个。其他绑定仍可使用。"
        }
        return "已被系统或其他应用占用，请换一组按键。其他绑定仍可使用。"
    }

    private func conflict(for next: KeyCombo, excluding original: KeyCombo?) -> HotKeyCenter.Conflict? {
        if let other = combo?.values.first(where: { $0 != original && $0.overlaps(next) }) {
            return HotKeyCenter.Conflict(combo: other, owner: String(localized: "当前这一项"))
        }
        // 原绑定登记失败时，相同按键可能属于别的动作，不能把它排除掉。
        let registered = original.flatMap { registration?.failed.contains($0) == false ? $0 : nil }
        return HotKeyCenter.shared.conflict(for: next, excluding: registered)
    }

    /// 优先给出只需改一处的建议；组合键最多四个修饰键，最多检查 3⁴ 种选择。
    private func availableVariant(of next: KeyCombo, excluding original: KeyCombo?) -> KeyCombo? {
        var options = [next]
        for modifier in next.activeModifiers {
            let sides = [ModifierSide.left, .right].filter { $0 != next.side(for: modifier) }
            options += options.flatMap { option in sides.map { option.withSide($0, for: modifier) } }
        }
        func changes(_ option: KeyCombo) -> Int {
            next.activeModifiers.filter { next.side(for: $0) != option.side(for: $0) }.count
        }
        return options.dropFirst().sorted { changes($0) < changes($1) }
            .first { conflict(for: $0, excluding: original) == nil }
    }
}
