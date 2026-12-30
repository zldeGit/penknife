import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

/// 按快捷键呼出的剪贴板历史列表：一个浮在其他应用上面的小窗口。
/// 它能接收按键（打字搜索、上下选择、回车粘贴），但不会把工具箱切成当前应用，
/// 所以关掉之后，粘贴的内容还是落在用户原来正在用的那个应用里。
@MainActor
final class ClipboardPanel {
    private unowned let store: ClipboardStore
    private let model = ClipboardPanelModel()
    private var panel: FloatingPanel?
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    private static let size = NSSize(width: 540, height: 460)

    init(store: ClipboardStore) {
        self.store = store
    }

    var isVisible: Bool { panel != nil }

    func show() {
        close()
        model.reset()
        model.selectedID = model.visibleItems(in: store).first?.id

        // 放在鼠标所在那块屏幕的中间偏上。
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(origin: .zero, size: Self.size)
        let origin = NSPoint(
            x: area.midX - Self.size.width / 2,
            y: min(area.midY - Self.size.height / 2 + area.height * 0.1, area.maxY - Self.size.height - 8)
        )

        let panel = FloatingPanel(contentRect: NSRect(origin: origin, size: Self.size))
        panel.contentView = NSHostingView(rootView: ClipboardListView(
            store: store,
            model: model,
            onPaste: { [weak self] item in self?.store.paste(item) },
            onConvert: { [weak self] conversion in self?.convert(conversion) },
            onRunAI: { [weak self] command, item in self?.runAI(command, on: item) }
        ))
        panel.setFrame(NSRect(origin: origin, size: Self.size), display: true)
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        self.panel = panel

        installKeyMonitor()
        // 用户点了别处、列表不再接收按键时，自动关掉。
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.close()
            }
        }
    }

    func close() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
        resignObserver = nil
        panel?.close()
        panel = nil
    }

    // MARK: - 按键

    /// 搜索框一直握着输入焦点，方向键、回车、Esc 会先到它那里。
    /// 这里抢在它前面把这几个键拦下来，用来选择、粘贴和关闭；其他键照常交给搜索框打字。
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, event.window === panel else { return event }
            // 正在用输入法拼字时（候选词还没上屏），回车和方向键是给输入法用的，不拦。
            if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() {
                return event
            }
            switch Int(event.keyCode) {
            case kVK_DownArrow:
                self.model.moveSelection(by: 1, in: self.store)
            case kVK_UpArrow:
                self.model.moveSelection(by: -1, in: self.store)
            case kVK_Return, kVK_ANSI_KeypadEnter:
                if let item = self.model.selectedItem(in: self.store) {
                    self.store.paste(item)
                }
            case kVK_Escape:
                self.close()
            default:
                return event
            }
            return nil
        }
    }

    // MARK: - 转换和 AI

    /// 用户点了某个转换按钮：结果放进剪贴板，作为新的一条排到最上面并选中，再按回车就能粘贴。
    private func convert(_ conversion: DevConversion) {
        let item = store.adopt(conversion.result)
        model.query = ""
        model.selectedID = item.id
        Toast.show("已转换，结果已放进剪贴板")
    }

    /// 对一条文字记录执行一条 AI 指令。列表先关掉，回答显示在列表原来的位置旁边。
    private func runAI(_ command: AICommand, on item: ClipboardItem) {
        guard let text = item.text else { return }
        let frame = panel?.frame
        close()
        AIRunner.run(
            title: command.name,
            request: AIRequest(prompt: command.prompt, text: text),
            near: frame
        )
    }
}

/// 列表窗口自己的状态：搜索词、当前选中的是哪一条。
@MainActor
@Observable
final class ClipboardPanelModel {
    var query = ""
    var selectedID: UUID?

    /// 各条记录能做哪些转换。只在列表打开期间、某一条显示出来时才算，算过的留着复用；下次打开列表重新算。
    @ObservationIgnored private var conversionCache: [UUID: [DevConversion]] = [:]

    /// 每次打开列表时调用：清掉上次的搜索词和转换结果。
    func reset() {
        query = ""
        conversionCache = [:]
        selectedID = nil
    }

    /// 符合搜索词的记录，置顶的排最前面。
    func visibleItems(in store: ClipboardStore) -> [ClipboardItem] {
        let keyword = query.trimmingCharacters(in: .whitespaces)
        let matched = keyword.isEmpty
            ? store.items
            : store.items.filter { ($0.text ?? "图片").localizedCaseInsensitiveContains(keyword) }
        return matched.filter(\.isPinned) + matched.filter { !$0.isPinned }
    }

    func selectedItem(in store: ClipboardStore) -> ClipboardItem? {
        let items = visibleItems(in: store)
        return items.first { $0.id == selectedID } ?? items.first
    }

    func moveSelection(by offset: Int, in store: ClipboardStore) {
        let items = visibleItems(in: store)
        guard !items.isEmpty else { return }
        let current = items.firstIndex { $0.id == selectedID } ?? -1
        let next = min(max(current + offset, 0), items.count - 1)
        selectedID = items[next].id
    }

    func conversions(for item: ClipboardItem) -> [DevConversion] {
        if let cached = conversionCache[item.id] {
            return cached
        }
        let result = item.text.map(DevTools.conversions(for:)) ?? []
        conversionCache[item.id] = result
        return result
    }
}

// MARK: - 界面

private struct ClipboardListView: View {
    let store: ClipboardStore
    let model: ClipboardPanelModel
    let onPaste: (ClipboardItem) -> Void
    let onConvert: (DevConversion) -> Void
    let onRunAI: (AICommand, ClipboardItem) -> Void

    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var model = model
        let items = model.visibleItems(in: store)

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索剪贴板历史", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($searchFocused)
                Text("\(items.count) 条").font(.callout).foregroundStyle(.secondary)
            }
            .padding(12)

            Divider()

            if items.isEmpty {
                ContentUnavailableView {
                    Label(store.items.isEmpty ? "还没有记录" : "没有找到", systemImage: "list.clipboard")
                } description: {
                    Text(store.items.isEmpty ? "复制一些文字或图片后，它们会出现在这里。" : "换个词试试。")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(items) { item in
                                ClipboardRow(
                                    item: item,
                                    isSelected: item.id == model.selectedID,
                                    thumbnail: item.kind == .image ? store.thumbnail(for: item) : nil,
                                    conversions: model.conversions(for: item),
                                    onPaste: { onPaste(item) },
                                    onConvert: onConvert,
                                    onTogglePin: { store.togglePin(item.id) },
                                    onDelete: { store.remove(item.id) },
                                    onRunAI: { command in onRunAI(command, item) }
                                )
                                .id(item.id)
                            }
                        }
                        .padding(6)
                    }
                    // 用方向键选到看不见的条目时，把它滚到看得见的位置。
                    .onChange(of: model.selectedID) { _, selected in
                        if let selected {
                            proxy.scrollTo(selected)
                        }
                    }
                }
            }

            Divider()

            Text("↑↓ 选择 · 回车粘贴 · Esc 关闭 · 右键更多操作")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        // 列表一打开，输入焦点就在搜索框里，直接打字就是搜索。
        .defaultFocus($searchFocused, true)
        .onAppear { searchFocused = true }
        // 搜索词变了：选中的那条如果已经不在列表里，就回到第一条。
        .onChange(of: model.query) {
            let visible = model.visibleItems(in: store)
            if !visible.contains(where: { $0.id == model.selectedID }) {
                model.selectedID = visible.first?.id
            }
        }
    }
}

private struct ClipboardRow: View {
    let item: ClipboardItem
    let isSelected: Bool
    let thumbnail: NSImage?
    let conversions: [DevConversion]
    let onPaste: () -> Void
    let onConvert: (DevConversion) -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void
    let onRunAI: (AICommand) -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            content

            Spacer(minLength: 8)

            // 认出是时间戳、JSON 这类内容时，这里多出转换按钮。
            ForEach(conversions, id: \.title) { conversion in
                Button(conversion.title) { onConvert(conversion) }
                    .controlSize(.small)
            }

            if isSelected || isHovering {
                Button(action: onTogglePin) {
                    Image(systemName: item.isPinned ? "pin.slash" : "pin")
                }
                .buttonStyle(.borderless)
                .help(item.isPinned ? "取消置顶" : "置顶")

                Button(action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("删除这一条")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected ? Color.accentColor.opacity(0.2) : (isHovering ? Color.primary.opacity(0.06) : .clear),
            in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onPaste)
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("粘贴", action: onPaste)
            Button(item.isPinned ? "取消置顶" : "置顶", action: onTogglePin)
            if item.kind == .text {
                Menu("让 AI 处理") {
                    ForEach(AISettings.shared.commands) { command in
                        Button(command.name) { onRunAI(command) }
                    }
                }
            }
            if !conversions.isEmpty {
                Divider()
                ForEach(conversions, id: \.title) { conversion in
                    Button(conversion.title) { onConvert(conversion) }
                }
            }
            Divider()
            Button("删除", role: .destructive, action: onDelete)
        }
    }

    @ViewBuilder private var content: some View {
        switch item.kind {
        case .text:
            Text(item.preview)
                .lineLimit(2)
                .truncationMode(.tail)
        case .image:
            HStack(spacing: 8) {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 140, maxHeight: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
                if let width = item.pixelWidth, let height = item.pixelHeight {
                    Text("图片 \(width) × \(height)").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}
