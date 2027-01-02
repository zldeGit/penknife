import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

/// 显示一段结果的小窗口：AI 的回答、译文、从图里提取出来的文字都用它。
/// 它浮在其他应用上面，可以拖动。点它外面的任何地方就关掉；点图钉钉住的一直留在屏幕上。
@MainActor
final class ResultPanel {
    /// 内容太长，要用户点一下才发给 AI。
    struct Confirmation {
        let characters: Int
        /// 开头的一小段，让用户认出这是什么。
        let preview: String
        let onConfirm: () -> Void
    }

    /// 翻译的原文。处理的是图片时没有文字。
    struct Original {
        let text: String?
        let isChinese: Bool

        init(text: String?) {
            self.text = text
            isChinese = text.map(Speaker.isChinese) ?? false
        }
    }

    @MainActor
    @Observable
    final class Model {
        var title: String
        var answer: AIAnswer?
        /// 有值时先显示确认，不显示回答。
        var confirmation: Confirmation?
        /// 是否显示"替换原文"按钮。
        var canReplace = false
        /// 钉住：点外面也不关。
        var isPinned = false
        /// 这是一次翻译时才有值，决定朗读哪一边。
        var original: Original?

        init(title: String) {
            self.title = title
        }

        /// 要朗读、要标音标的是外语那一边：原文是中文就取译文，其他时候取原文。
        /// 译文没生成完时还不能读；从图片译成中文的，手里没有外语的文字。
        var foreignText: String? {
            guard let original else { return nil }
            if let text = original.text, !original.isChinese { return text }
            guard let answer, answer.isComplete, !answer.isLoading else { return nil }
            if original.text == nil, Speaker.isChinese(answer.text) { return nil }
            return answer.text
        }
    }

    let model: Model
    /// 显示的是哪条指令的回答；不是指令的回答时为 nil。
    let command: UUID?
    /// 用户点了"替换原文"。小窗口此时已经关掉，参数是要写回去的文字。
    var onReplace: ((String) -> Void)?
    /// 关掉之后还能不能再看到这份回答。能的话，没生成完也接着生成；不能就停下，不白花钱。
    var keepsAnswer = false

    private let panel: FloatingPanel
    private var clickMonitors: [Any] = []
    /// 没有拿走按键，用户原来的输入框还在接收按键。
    private var leavesKeyboard = false
    /// 开着的小窗口都记在这里，否则没人持有它们，会被系统回收。
    private static var open: [ResultPanel] = []

    private static let size = NSSize(width: 400, height: 280)

    /// - Parameter anchor: 小窗口贴着它放（屏幕坐标）。传 nil 就放在鼠标旁边。
    init(title: String, command: UUID? = nil, near anchor: NSRect?) {
        model = Model(title: title)
        self.command = command
        panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: Self.size))
        panel.contentView = ResultHostingView(rootView: ResultPanelView(
            model: model,
            onCopy: { [weak self] in self?.copy() },
            onReplace: { [weak self] in self?.replace() },
            onRegenerate: { [weak self] in self?.regenerate() },
            onPin: { [weak self] in self?.togglePin() },
            onClose: { [weak self] in self?.close() }
        ))
        panel.setFrame(NSRect(origin: Self.origin(near: anchor), size: Self.size), display: true)
        panel.onCancel = { [weak self] in self?.close() }
        installClickMonitors()
        Self.open.append(self)
    }

    /// 显示出来。
    ///
    /// - Parameter takingKeyboard: 传 false 时按键留给用户原来的应用，只临时借用 Esc 和 ⌘回车。
    ///   有的应用（2027-01-01 在微信里遇到）输入框一失去按键，选中就没了，“替换原文”会变成在旁边插入。
    ///   借不到这两个键时，退回到自己接收按键，保证 Esc 能用。
    func present(takingKeyboard: Bool) {
        leavesKeyboard = !takingKeyboard
        Self.updateBorrowedKeys()
        if leavesKeyboard, Self.borrowed == nil { leavesKeyboard = false }
        updateKeyFocus()
        if leavesKeyboard {
            panel.orderFrontRegardless()
        } else {
            bringToFront()
        }
    }

    /// 能替换原文时，点小窗口里的任何地方都不拿走按键，否则原文的选中就没了。
    /// 其他时候，点按钮不拿走，点回答里的文字才拿走，这样可以选中一部分按 ⌘C。
    private func updateKeyFocus() {
        panel.acceptsKeyFocus = !leavesKeyboard || !model.canReplace || model.isPinned
        panel.becomesKeyOnlyIfNeeded = leavesKeyboard
    }

    private func togglePin() {
        model.isPinned.toggle()
        updateKeyFocus()
        // 钉住的会在屏幕上留很久，不能一直占着别的应用的 Esc。
        Self.updateBorrowedKeys()
    }

    func close() {
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors = []
        if !keepsAnswer { model.answer?.cancel() }
        Speaker.shared.stop(owner: ObjectIdentifier(model))
        panel.close()
        Self.open.removeAll { $0 === self }
        Self.updateBorrowedKeys()
    }

    // MARK: - 临时借用的键

    private static var borrowed: HotKeyCenter.Registration?
    private static var borrowsReplace = false
    private static var keyWindowObservers: [NSObjectProtocol] = []

    /// 有小窗口开着、但把按键留给了用户的应用。
    static var isBorrowingKeys: Bool { borrowed != nil }

    /// 借来的键归哪个小窗口用：没拿走按键、也没钉住的里面，最后打开的那个。
    private static var borrower: ResultPanel? {
        open.last { $0.leavesKeyboard && !$0.model.isPinned }
    }

    /// 需要时借 Esc 和 ⌘回车，不需要了马上还。
    private static func updateBorrowedKeys() {
        watchKeyWindow(borrower != nil)
        // Penknife 自己的其他窗口（剪贴板列表、设置）正在接收按键时，Esc 该归它们。
        let keyWindow = NSApp.keyWindow
        let isOthers = keyWindow != nil && !open.contains { $0.panel === keyWindow }
        let needed = isOthers ? nil : borrower
        let needsReplace = needed?.model.canReplace == true
        if needed != nil, borrowed != nil, borrowsReplace == needsReplace { return }

        if let borrowed { HotKeyCenter.shared.unregister(borrowed) }
        borrowed = nil
        borrowsReplace = needsReplace
        guard needed != nil else { return }
        var keys: [(KeyCombo, @MainActor () -> Void)] = [
            (KeyCombo(keyCode: UInt32(kVK_Escape), modifiers: 0), { borrower?.close() }),
        ]
        if needsReplace {
            keys.append((KeyCombo(keyCode: UInt32(kVK_Return), modifiers: UInt32(cmdKey)), { borrower?.replace() }))
        }
        borrowed = HotKeyCenter.shared.registerTemporarily(keys)
    }

    /// 借着键的时候，留意 Penknife 自己有没有别的窗口开始或不再接收按键。
    private static func watchKeyWindow(_ isNeeded: Bool) {
        guard isNeeded == keyWindowObservers.isEmpty else { return }
        keyWindowObservers.forEach(NotificationCenter.default.removeObserver)
        keyWindowObservers = []
        guard isNeeded else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            keyWindowObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                // 通知发出时还没切换完，等这一轮处理完再看。
                DispatchQueue.main.async { updateBorrowedKeys() }
            })
        }
    }

    /// 让它接收按键，这样一出现就能按 Esc 关掉，也能直接选中里面的文字。
    /// 它不会把 Penknife 切成当前应用；关掉之后，按键回到用户原来的应用，所以"替换原文"仍然能贴回原处。
    func bringToFront() {
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    /// 正在接收按键的那个小窗口。
    static var withKeyboard: ResultPanel? { open.first { $0.panel.isKeyWindow } }

    var isOpen: Bool { Self.open.contains { $0 === self } }

    /// 把按键还给用户原来的应用，自己留在屏幕上。
    /// 系统没有直接"让出按键"的办法，所以收起来再放回去，放回去时不要按键。
    func releaseKeyboard() {
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    /// 关掉某条指令开着的小窗口。
    static func closeAll(command: UUID, includingPinned: Bool, except kept: ResultPanel? = nil) {
        for panel in open where panel.command == command && panel !== kept
            && (includingPinned || !panel.model.isPinned) {
            panel.close()
        }
    }

    /// 正显示着这份回答的小窗口。
    static func showing(_ answer: AIAnswer) -> ResultPanel? {
        open.first { $0.model.answer === answer }
    }

    /// 只认鼠标点击，不看窗口是否还在接收按键：用 ⌘Tab 切到别的应用对照原文时，它应该留着。
    private func installClickMonitors() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        // 点在别的应用上。
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.closeUnlessPinned() }
        }) {
            clickMonitors.append(monitor)
        }
        // 点在 Penknife 自己的其他窗口上。比小窗口层级更高的是它弹出来的右键菜单之类，不算外面。
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window !== self.panel,
                      (event.window?.level ?? .normal) <= self.panel.level else { return }
                self.closeUnlessPinned()
            }
            return event
        }) {
            clickMonitors.append(monitor)
        }
    }

    private func closeUnlessPinned() {
        if !model.isPinned { close() }
    }

    private func regenerate() {
        let settings = AISettings.shared
        guard settings.isConfigured, let apiKey = settings.apiKey() else {
            Toast.show(verbatim: AIError.notConfigured.localizedDescription, seconds: 4)
            return
        }
        model.answer?.generate(service: settings.service, apiKey: apiKey)
    }

    private func copy() {
        SelectedText.stopWaiting()
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(model.answer?.text ?? "", forType: .string)
        // 对这条指令来说这不是新内容。不然再按一次翻译，会把刚复制的译文又翻回去。
        if let command {
            AIAnswers.shared.ignoreOwnAnswer(command: command, changeCount: pasteboard.changeCount)
        }
        Toast.show("已复制")
    }

    private func replace() {
        // ⌘回车是借来的键，不经过按钮，没生成完时要在这里拦住。
        guard model.canReplace, let answer = model.answer, answer.isComplete, !answer.isLoading else { return }
        let text = answer.text
        let handler = onReplace
        // 先关掉自己，把按键还给原来的应用，再去写回。
        close()
        handler?(text)
    }

    /// 优先放在 anchor 右边，放不下放左边，再放不下放下面；最后保证不超出屏幕。
    private static func origin(near anchor: NSRect?) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let anchor = anchor ?? NSRect(x: mouse.x, y: mouse.y, width: 1, height: 1)
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(origin: .zero, size: size)
        let gap: CGFloat = 10

        var origin = NSPoint(x: anchor.maxX + gap, y: anchor.maxY - size.height)
        if origin.x + size.width > area.maxX {
            origin.x = anchor.minX - gap - size.width
        }
        if origin.x < area.minX {
            origin = NSPoint(x: anchor.minX, y: anchor.minY - gap - size.height)
        }
        origin.x = min(max(origin.x, area.minX + gap), area.maxX - size.width - gap)
        origin.y = min(max(origin.y, area.minY + gap), area.maxY - size.height - gap)
        return origin
    }
}

/// 小窗口不接收按键时，第一下点击也要能直接点到按钮。
private final class ResultHostingView: NSHostingView<ResultPanelView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct ResultPanelView: View {
    let model: ResultPanel.Model
    let onCopy: () -> Void
    let onReplace: () -> Void
    let onRegenerate: () -> Void
    let onPin: () -> Void
    let onClose: () -> Void

    private var isLoading: Bool { model.answer?.isLoading ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                // 标题这一栏是拖动窗口的"把手"：按住它可以把窗口拖到别处。
                HStack {
                    Text(model.title).font(.headline)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .overlay(WindowDragHandle())
                .help("按住这里可以拖动窗口")
                if model.answer?.canRegenerate == true {
                    Button(action: onRegenerate) {
                        Image(systemName: "arrow.clockwise").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("不用现成的结果，重新问一次 AI")
                }
                Button(action: onPin) {
                    Image(systemName: model.isPinned ? "pin.fill" : "pin")
                        .foregroundStyle(model.isPinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                }
                .buttonStyle(.borderless)
                .help(model.isPinned ? "已钉住，点外面不会关。再点一下取消" : "钉住：点外面时不关")
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
                .help("关闭（Esc）")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            PronunciationView(model: model)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if let note = model.answer?.note, !isLoading {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }

            if let answer = model.answer, answer.errorMessage == nil, !answer.text.isEmpty {
                Divider()
                HStack(spacing: 8) {
                    Button("复制", systemImage: "doc.on.doc", action: onCopy)
                    // 断在半截的回答不让拿去替换原文。
                    if model.canReplace, answer.isLoading || answer.isComplete {
                        Button("替换原文", systemImage: "arrow.uturn.left", action: onReplace)
                            .keyboardShortcut(.return, modifiers: .command)
                            .help("用回答换掉选中的文字（⌘回车）")
                        Text(verbatim: "⌘↩").font(.caption).foregroundStyle(.secondary)
                    }
                    if let text = model.foreignText {
                        SpeakButton(source: .init(owner: ObjectIdentifier(model))) {
                            Speaker.shared.toggle($0, text: text)
                        }
                    }
                    Spacer()
                    if answer.isLoading {
                        ProgressView().controlSize(.small)
                        Text("正在生成…").font(.callout).foregroundStyle(.secondary)
                    }
                }
                // 没生成完时不能复制和替换，免得只拿到半句话。
                .disabled(isLoading)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private var content: some View {
        if let confirmation = model.confirmation {
            VStack(alignment: .leading, spacing: 10) {
                Text("剪贴板里有 \(confirmation.characters) 个字，确认后才会发给 AI。")
                Text(confirmation.preview)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(6)
                Spacer(minLength: 0)
                Button("发给 AI（回车）", action: confirmation.onConfirm)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        } else if let errorMessage = model.answer?.errorMessage {
            ScrollView {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        } else if let answer = model.answer, answer.isLoading, answer.text.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在等 AI 回答…").foregroundStyle(.secondary)
            }
            .padding(12)
        } else {
            ScrollView {
                Text(model.answer?.text ?? "")
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
    }
}

/// 喇叭按钮。正在读时变成停止。
private struct SpeakButton: View {
    let source: Speaker.Source
    let action: (Speaker.Source) -> Void

    private var isSpeaking: Bool { Speaker.shared.current == source }

    var body: some View {
        Button { action(source) } label: {
            Image(systemName: isSpeaking ? "stop.fill" : "speaker.wave.2")
                // 两个图标宽度不同，固定住，点的时候旁边的东西不会动。
                .frame(width: 18)
        }
        .help(isSpeaking ? "停止朗读" : "朗读")
        .accessibilityLabel(isSpeaking ? "停止朗读" : "朗读")
    }
}

/// 翻译单个英文单词时，显示在译文上方的音标。多音词一行一种读音。
private struct PronunciationView: View {
    let model: ResultPanel.Model
    @State private var pronunciation: Pronunciation?

    private var word: String? { model.foreignText.flatMap(Pronunciation.singleWord) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let pronunciation, let word {
                if pronunciation.headword.caseInsensitiveCompare(word) != .orderedSame {
                    Text("词典里只有原形 \(pronunciation.headword) 的音标")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(pronunciation.readings.enumerated()), id: \.offset) { index, reading in
                    row(reading, index: index, of: pronunciation)
                }
                Divider().padding(.top, 4)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, pronunciation == nil ? 0 : 8)
        // 窗口先出来，再去查词典。第一次查要几十毫秒。
        .task(id: word) { pronunciation = word.flatMap(SystemDictionary.pronunciation) }
    }

    private func row(_ reading: Pronunciation.Reading, index: Int, of pronunciation: Pronunciation) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            SpeakButton(source: .init(owner: ObjectIdentifier(model), reading: index)) {
                Speaker.shared.toggle($0, word: pronunciation.headword, reading: reading)
            }
            .buttonStyle(.borderless)
            // 只有一种读音时，不用靠词性区分。
            if pronunciation.readings.count > 1, !reading.parts.isEmpty {
                Text(reading.parts.map(\.name).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // 一行放不下时，英音和美音各占一行。
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { symbols(reading) }
                VStack(alignment: .leading, spacing: 2) { symbols(reading) }
            }
            .textSelection(.enabled)
        }
    }

    @ViewBuilder private func symbols(_ reading: Pronunciation.Reading) -> some View {
        if !reading.british.isEmpty {
            Text("英 /\(reading.british.joined(separator: ", "))/")
        }
        if !reading.american.isEmpty {
            Text("美 /\(reading.american.joined(separator: ", "))/")
        }
    }
}

/// 调用 AI 并把回答显示在小窗口里。各个工具要用 AI 时都走这里。
@MainActor
enum AIRunner {
    /// 对一份内容执行一条指令。最近处理过同样的内容时，直接显示那次的回答，不再请求。
    ///
    /// - Parameters:
    ///   - title: 小窗口的标题，一般是指令的名字。
    ///   - anchor: 小窗口贴着它放（屏幕坐标）；传 nil 放在鼠标旁边。
    ///   - allowReplace: 是否提供"替换原文"按钮（只在处理选中的文字时有意义）。
    ///   - confirmAbove: 文字超过这么多，而且没有现成的回答时，先让用户确认再发。
    static func run(
        _ command: AICommand, on input: AIInput, title: String, near anchor: NSRect?,
        allowReplace: Bool = false, confirmAbove: Int? = nil
    ) {
        // 现在就记下来。等用户点确认时再看就晚了：那之前他可能又复制了别的。
        let changeCount = NSPasteboard.general.changeCount
        let settings = AISettings.shared
        let existing = AIAnswers.shared.existing(
            command: command.id, prompt: command.prompt, service: settings.service, input: input
        )
        if existing != nil {
            AIAnswers.shared.remember(input, command: command.id, changeCount: changeCount)
        }

        // 同一条指令上一次开的小窗口换成新的，不会越按越多。钉住的留着。
        // 已经有窗口显示着这份回答时，就用那个窗口，留在原地不动。
        var shown: ResultPanel?
        if let existing { shown = ResultPanel.showing(existing) }
        ResultPanel.closeAll(command: command.id, includingPinned: false, except: shown)
        let panel = shown ?? ResultPanel(title: title, command: command.id, near: anchor)
        panel.model.title = title
        panel.keepsAnswer = true
        // 有没有"替换原文"只看这一次：现在选中着文字才有，否则会贴到别的地方去。
        panel.model.canReplace = allowReplace
        if command.id == AICommand.translateID {
            if case .text(let text) = input {
                panel.model.original = .init(text: text)
            } else {
                panel.model.original = .init(text: nil)
            }
        }
        if allowReplace {
            panel.onReplace = { replaceOriginal(with: $0) }
        } else {
            panel.onReplace = nil
        }
        if shown != nil {
            panel.present(takingKeyboard: false)
            return
        }

        if existing == nil, let confirmAbove, case .text(let text) = input, text.count > confirmAbove {
            defer { panel.present(takingKeyboard: true) }
            let preview = String(text.drop { $0.isWhitespace }.prefix(300))
            panel.model.confirmation = .init(characters: text.count, preview: preview) { [weak panel] in
                guard let panel else { return }
                panel.model.confirmation = nil
                panel.model.answer = answer(command, on: input, changeCount: changeCount)
            }
        } else {
            panel.model.answer = existing ?? answer(command, on: input, changeCount: changeCount)
            panel.present(takingKeyboard: false)
        }
    }

    /// 发出一次新的请求，并记下来供以后直接显示。
    private static func answer(_ command: AICommand, on input: AIInput, changeCount: Int) -> AIAnswer {
        let settings = AISettings.shared
        guard settings.isConfigured, let apiKey = settings.apiKey() else {
            return AIAnswer(errorMessage: AIError.notConfigured.localizedDescription)
        }
        let answer = AIAnswer(request: input.request(prompt: command.prompt))
        answer.generate(service: settings.service, apiKey: apiKey)
        AIAnswers.shared.add(answer, command: command.id, prompt: command.prompt, input: input)
        AIAnswers.shared.remember(input, command: command.id, changeCount: changeCount)
        return answer
    }

    /// 问一次性的问题（截图的"问 AI"）。重新截的图总是一张新图，回答找不回来，所以小窗口一开始就钉住。
    static func ask(title: String, request: AIRequest, near anchor: NSRect?) {
        let panel = ResultPanel(title: title, near: anchor)
        panel.model.isPinned = true
        panel.present(takingKeyboard: true)
        let settings = AISettings.shared
        guard settings.isConfigured, let apiKey = settings.apiKey() else {
            panel.model.answer = AIAnswer(errorMessage: AIError.notConfigured.localizedDescription)
            return
        }
        let answer = AIAnswer(request: request)
        panel.model.answer = answer
        answer.generate(service: settings.service, apiKey: apiKey)
    }

    /// 不调用 AI，直接显示一段现成的文字（例如从图里提取出来的字）。
    static func showText(title: String, text: String, near anchor: NSRect?) {
        let panel = ResultPanel(title: title, near: anchor)
        panel.model.answer = AIAnswer(text: text)
        panel.present(takingKeyboard: true)
    }

    private static func replaceOriginal(with text: String) {
        Task {
            // 等小窗口彻底关掉、原来的应用重新接收按键。
            try? await Task.sleep(for: .milliseconds(150))
            await SelectedText.replace(with: text)
        }
    }
}
