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

    /// 每条指令上一次开出来的结果小窗口。
    @ObservationIgnored private var panels: [UUID: ResultPanel] = [:]
    /// 正在取选中文字的指令。
    @ObservationIgnored private var reading: Set<UUID> = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    /// 一次最多发这么多字给 AI。不小心全选了一整篇长文档再按快捷键时，拦下来，免得白花钱。
    private static let maxCharacters = 30000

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
        panels.removeValue(forKey: id)?.close()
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

    /// 用户按下了某条指令的快捷键：取出选中的文字，交给 AI，回答显示在文字旁边的小窗口里。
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

        // 连按的处理分两段：
        // 1. 还在取选中文字时再按，直接忽略，免得同时替用户按两次 ⌘C。
        // 2. 取到文字后，先关掉这条指令上一次开的小窗口（不管它答完没有）再开新的。
        //    这样同一条指令在屏幕上始终只有一个小窗口，不会越按越多。
        guard !reading.contains(id) else { return }
        reading.insert(id)

        Task {
            defer { reading.remove(id) }
            guard let selection = await SelectedText.read() else {
                Toast.show("没有选中文字")
                return
            }
            guard selection.text.count <= Self.maxCharacters else {
                Toast.show("选中的文字太长（\(selection.text.count) 个字），请缩小范围后再试。", seconds: 4)
                return
            }
            panels[id]?.close()
            panels[id] = AIRunner.run(
                title: command.name,
                request: AIRequest(prompt: command.prompt, text: selection.text),
                near: selection.bounds,
                allowReplace: true
            )
        }
    }
}
