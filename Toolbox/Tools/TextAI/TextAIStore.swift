import AppKit
import Observation

/// “AI 助手”这个工具的全部状态：指令的快捷键登记、选中文字后的触发、接口的测试连接。
///
/// 接口地址、模型、密钥和指令清单本身存在共用的 `AISettings.shared` 里（截图和剪贴板也要用），
/// 这里只负责改它、存它，以及把指令的快捷键交给系统。
@MainActor
@Observable
final class TextAIStore {
    /// “测试连接”的结果。
    enum TestResult {
        case success(String)
        case failure(String)
    }

    /// 测试连接时顺带发现的情况（例如"这个模型不接受现在选的思考等级"）。
    private(set) var testNote: String?

    /// 改思考等级。下拉框一选就生效，马上写进设置文件。
    func setReasoningEffort(_ value: String) {
        settings.reasoningEffort = value
        settings.save()
    }

    private(set) var registrations: [UUID: HotKeyCenter.Registration] = [:]
    /// 用户是否已经给 Penknife“辅助功能”授权。取选中的文字、替换原文都要它。
    private(set) var accessibilityGranted = false
    /// 正在测试连接。
    private(set) var isTesting = false
    private(set) var testResult: TestResult?

    /// 正在取选中文字的指令。
    @ObservationIgnored private var reading: Set<UUID> = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    /// 一次最多发这么多字给 AI。不小心全选了一整篇长文档再按快捷键时，拦下来，免得白花钱。
    private static let maxCharacters = 30000
    /// 剪贴板里的文字超过这么多，先让用户点一下再发。主动选中的文字不用确认。
    private static let confirmAbove = 3000

    private var settings: AISettings { AISettings.shared }

    init() {
        // “翻译”有自己的固定编号，别处靠它直接调用翻译。设置文件被改坏、缺了这一条时补回来。
        if settings.translateCommand == nil, let preset = Self.translatePreset {
            settings.commands.insert(preset, at: 0)
            settings.save()
        }
        refreshPermission()
        for command in orderedCommands where command.combo != nil { register(command) }
    }

    // MARK: - 指令清单

    /// 界面上的显示顺序：“翻译”永远排最前，其余按添加的先后。
    var orderedCommands: [AICommand] {
        let translate = settings.commands.filter { $0.id == AICommand.translateID }
        let others = settings.commands.filter { $0.id != AICommand.translateID }
        return translate + others
    }

    func isTranslate(_ id: UUID) -> Bool {
        id == AICommand.translateID
    }

    func setName(_ name: String, for id: UUID) {
        // “翻译”的名字不让改：截图和剪贴板那边按这个名字显示它。
        guard !isTranslate(id), let index = index(of: id) else { return }
        settings.commands[index].name = name
        scheduleSave()
    }

    func setPrompt(_ prompt: String, for id: UUID) {
        guard let index = index(of: id) else { return }
        settings.commands[index].prompt = prompt
        scheduleSave()
    }

    func setCombo(_ combo: ShortcutBindings?, for id: UUID) {
        guard let index = index(of: id) else { return }
        settings.commands[index].combo = combo
        saveNow()
        register(settings.commands[index])
    }

    func addCommand() {
        settings.commands.append(AICommand(name: String(localized: "新指令"), prompt: ""))
        saveNow()
    }

    func delete(_ id: UUID) {
        guard !isTranslate(id) else { return }
        ShortcutRecorder.shared.stop()
        if let registration = registrations.removeValue(forKey: id) {
            HotKeyCenter.shared.unregister(registration)
        }
        ResultPanel.closeAll(command: id, includingPinned: true)
        AIAnswers.shared.forget(command: id)
        settings.commands.removeAll { $0.id == id }
        saveNow()
        for command in orderedCommands where command.combo != nil { register(command) }
    }

    /// 把被删掉的预置指令补回来。用户改过、还留着的条目不动。
    /// 按固定编号认，这样换了系统语言、名字不一样时也不会补出重复的；早期版本存下的没有固定编号，再按名字认一次。
    func restorePresets() {
        for preset in AICommand.presets {
            if preset.id == AICommand.translateID {
                if settings.translateCommand == nil {
                    settings.commands.insert(preset, at: 0)
                }
            } else if !settings.commands.contains(where: { $0.id == preset.id || $0.name == preset.name }) {
                settings.commands.append(preset)
            }
        }
        saveNow()
        for command in orderedCommands where command.combo != nil { register(command) }
    }

    private func index(of id: UUID) -> Int? {
        settings.commands.firstIndex { $0.id == id }
    }

    private static var translatePreset: AICommand? {
        AICommand.presets.first { $0.id == AICommand.translateID }
    }

    // MARK: - 接口设置

    func setBaseURL(_ value: String) {
        settings.baseURL = value
        testResult = nil
        scheduleSave()
    }

    func setModel(_ value: String) {
        settings.model = value
        testResult = nil
        scheduleSave()
    }

    /// 把密钥存进钥匙串。返回是否真的存进去了。
    /// 这里只确认“钥匙串里现在有没有”，不把密钥拿出来显示，也不写进日志。
    func saveAPIKey(_ key: String) -> Bool {
        settings.setAPIKey(key)
        testResult = nil
        return settings.apiKey() != nil
    }

    func clearAPIKey() {
        settings.setAPIKey("")
        testResult = nil
    }

    /// 用当前填的地址、模型、密钥发一个很小的请求，看接口通不通。只在用户点“测试连接”时才发。
    func testConnection() {
        guard !isTesting else { return }
        guard settings.isConfigured, let apiKey = settings.apiKey() else {
            testResult = .failure(String(localized: "接口地址、模型、密钥三样要先填齐。"))
            return
        }
        let baseURL = settings.baseURL
        let model = settings.model
        let reasoningEffort = settings.reasoningEffort
        isTesting = true
        testResult = nil
        testNote = nil
        Task {
            do {
                let response = try await AIClient.complete(
                    AIRequest(prompt: String(localized: "只回复两个字：正常")),
                    baseURL: baseURL, model: model, apiKey: apiKey,
                    reasoningEffort: reasoningEffort
                )
                testResult = .success(response.text)
                testNote = response.note
            } catch {
                testResult = .failure(error.localizedDescription)
            }
            isTesting = false
        }
    }

    // MARK: - 存盘

    /// 输入框里每敲一个字都会走到这里。等用户停手 0.6 秒再写文件，不要敲一个字写一次盘。
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            self.saveTask = nil
            self.settings.save()
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        settings.save()
    }

    /// 还有没写进文件的改动就马上写。离开设置页时调用。
    func flushPendingSave() {
        guard saveTask != nil else { return }
        saveNow()
    }

    // MARK: - 授权

    func refreshPermission() {
        accessibilityGranted = KeySender.isTrusted
    }

    func requestPermission() {
        KeySender.promptForTrust()
        KeySender.openAccessibilitySettings()
    }

    // MARK: - 快捷键

    private func register(_ command: AICommand) {
        let id = command.id
        registrations[id] = HotKeyCenter.shared.update(
            registrations[id], to: command.combo,
            owner: { [weak self] in
                let name = self?.settings.commands.first { $0.id == id }?.name ?? command.name
                return String(localized: "AI 助手 · \(name)")
            }
        ) { [weak self] in
            self?.trigger(id)
        }
    }

    // MARK: - 选中文字后触发

    /// 用户按下了某条指令的快捷键：找到要处理的内容，交给 AI，回答显示在旁边的小窗口里。
    ///
    /// 内容按这个顺序找：选中的文字；从上次处理到现在没复制过新东西，就重新打开上次的；刚复制的文字或图片。
    /// 中间那一步是为了误关之后能找回来：点空白处关掉小窗口时，原来的选中往往也没了。
    private func trigger(_ id: UUID) {
        guard let command = settings.commands.first(where: { $0.id == id }) else { return }

        guard KeySender.isTrusted else {
            Toast.show(
                "“\(command.name)”需要“辅助功能”授权才能取到选中的文字。\n请在 系统设置 › 隐私与安全性 › 辅助功能 里打开 Penknife。",
                seconds: 5
            )
            KeySender.promptForTrust()
            return
        }
        // 先看配置，没配好就不去取文字（取文字可能要替用户按一次 ⌘C，没必要白按）。
        guard settings.isConfigured else {
            Toast.show("还没有配置 AI 接口。请打开 Penknife 的“AI 助手”页，填写接口地址、模型和密钥。", seconds: 5)
            return
        }
        guard !command.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            Toast.show("“\(command.name)”这条指令还没有写要求。", seconds: 3)
            return
        }

        // 还在取选中文字时再按，直接忽略，免得同时替用户按两次 ⌘C。
        guard !reading.contains(id) else { return }
        reading.insert(id)

        Task {
            defer { reading.remove(id) }
            let pasteboard = NSPasteboard.general
            // 结果小窗口开着时，按键归它，⌘C 到不了用户的应用。先把按键还回去再取文字。
            let front = ResultPanel.withKeyboard
            if let front {
                front.releaseKeyboard()
                try? await Task.sleep(for: .milliseconds(150))
            }
            defer {
                // 这次没有打开新窗口的话，按键还给它，Esc 才继续有用。
                // 打开了就不能还：新窗口特意没拿按键，还回去会让用户的输入框失焦，丢掉选中。
                if let front, front.isOpen, ResultPanel.withKeyboard == nil, !ResultPanel.isBorrowingKeys {
                    front.bringToFront()
                }
            }
            // 反应慢的应用晚交出选中的文字时，把已经打开的窗口换成它的。
            let selection = await SelectedText.read { self.run(command, on: $0) }

            if let selection {
                run(command, on: selection)
            } else if let input = AIAnswers.shared.lastInput(command: id, changeCount: pasteboard.changeCount) {
                AIRunner.run(command, on: input, title: String(localized: "\(command.name) · 上次"), near: nil)
            } else {
                runOnClipboard(command, pasteboard)
            }
        }
    }

    private func run(_ command: AICommand, on selection: SelectedText.Selection) {
        guard selection.text.count <= Self.maxCharacters else {
            Toast.show("选中的文字太长（\(selection.text.count) 个字），请缩小范围后再试。", seconds: 4)
            return
        }
        AIRunner.run(
            command, on: .text(selection.text), title: command.name, near: selection.bounds, allowReplace: true
        )
    }

    private func runOnClipboard(_ command: AICommand, _ pasteboard: NSPasteboard) {
        guard pasteboard.accessBehavior != .alwaysDeny else {
            Toast.show("没有选中文字，系统又不允许 Penknife 读剪贴板。\n可以在 系统设置 › 隐私与安全性 里改。", seconds: 4)
            return
        }
        // 密码管理器声明了"别拿去用"的内容，不发给 AI。
        let content = PasteboardGuard.isPrivate(pasteboard) ? nil : PasteboardContent.read(pasteboard)
        let input: AIInput
        switch content {
        case .text(let text):
            guard text.count <= Self.maxCharacters else {
                Toast.show("剪贴板里的文字太长（\(text.count) 个字），请缩小范围后再试。", seconds: 4)
                return
            }
            input = .text(text)
        case .image(let data):
            let fingerprint = ImageForAI.fingerprint(data)
            if let known = AIAnswers.shared.image(fingerprint: fingerprint) {
                input = known
            } else if let jpeg = ImageForAI.jpeg(from: data) {
                input = .image(fingerprint: fingerprint, jpeg: jpeg)
            } else {
                Toast.show("这张图没法转成能发送的格式", seconds: 3)
                return
            }
        case nil:
            Toast.show("没有选中文字，剪贴板里也没有能用的文字或图片", seconds: 2.5)
            return
        }
        AIRunner.run(
            command, on: input, title: String(localized: "\(command.name) · 剪贴板"), near: nil,
            confirmAbove: Self.confirmAbove
        )
    }
}
