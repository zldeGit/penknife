import AppKit
import Carbon.HIToolbox
import Observation

/// "快捷键打开应用"这个工具的全部状态：应用列表、存盘、向系统登记快捷键。
@MainActor
@Observable
final class AppLauncherStore {
    /// 本机已安装的全部应用（自动扫描得到）加上系统功能，按名称排序。设过快捷键的带着它的快捷键。
    private(set) var entries: [AppEntry] = []
    private(set) var registrations: [String: HotKeyCenter.Registration] = [:]
    /// 用户是否已经给 Penknife 授予辅助功能权限。只有系统功能用得到。
    private(set) var accessibilityGranted = false
    /// 系统里"显示聚焦搜索"现在设的快捷键；用户把它关掉了则为 nil。
    private(set) var spotlightShortcut: KeyCombo?

    /// 在聚焦窗口里切到剪贴板历史要按的键：⌘4。
    static let clipboardKeyInSpotlight = KeyCombo(
        keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey)
    )

    @ObservationIgnored private let fileURL: URL

    init() {
        let directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Toolbox", isDirectory: true)
        fileURL = directory.appendingPathComponent("app-launcher.json")
        entries = loadSaved()
        refreshInstalledApps()
        refreshSystemStatus()
        for entry in entries where entry.combo != nil { register(entry) }
    }

    // MARK: - 应用列表

    /// 重新扫描已安装的应用。每次打开窗口时调用，新装的应用会自动出现在列表里。
    func refreshInstalledApps() {
        let combos = Dictionary(
            entries.compactMap { entry in entry.combo.map { (entry.id, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        var merged = InstalledApps.scan() + SystemFunction.allCases.map(AppEntry.init(systemFunction:))
        let scannedIDs = Set(merged.map(\.id))
        for index in merged.indices {
            merged[index].combo = combos[merged[index].id]
        }
        // 设过快捷键、但这次没扫到的应用（例如装在别的位置）继续保留，快捷键不丢。
        merged += entries.filter { $0.combo != nil && !scannedIDs.contains($0.id) }
        merged.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        entries = merged
    }

    /// 给某一项设快捷键；传 nil 是清掉。
    func setCombo(_ combo: ShortcutBindings?, for id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].combo = combo
        save()
        register(entries[index])
    }

    // MARK: - 快捷键按下后做的事

    private func activate(_ entry: AppEntry) {
        switch entry.systemFunction {
        case .clipboardHistory: showClipboardHistory()
        case nil: launch(entry)
        }
    }

    /// 应用没开就启动它；已经开着就把它切到最前面；已经在最前面了（再按一次）就把它隐藏。
    func launch(_ entry: AppEntry) {
        let url = entry.resolvedURL
        let name = entry.name

        if let front = NSWorkspace.shared.frontmostApplication,
           isSameApp(front, as: entry, at: url),
           // 应用在最前面但一个窗口都没有（例如窗口被关掉了）时不隐藏，走下面的"打开"，让它把窗口重新开出来。
           OnScreenWindows.exists(ownedBy: front.processIdentifier, normalLayerOnly: true) {
            front.hide()
            Log.info("\(name) 已在最前面，隐藏它")
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        // 系统在后台线程调用这个回调，所以标成可跨线程。
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { @Sendable _, error in
            if let error {
                Log.info("打开 \(name) 失败：\(error.localizedDescription)")
            } else {
                Log.info("已打开 \(name)")
            }
        }
    }

    private func isSameApp(_ running: NSRunningApplication, as entry: AppEntry, at url: URL) -> Bool {
        if let bundleIdentifier = entry.bundleIdentifier {
            return running.bundleIdentifier == bundleIdentifier
        }
        return running.bundleURL?.standardizedFileURL.path == url.standardizedFileURL.path
    }

    // MARK: - 系统功能

    /// 重新读取两项系统状态：辅助功能授权、聚焦的快捷键。窗口回到最前面时调用。
    func refreshSystemStatus() {
        accessibilityGranted = KeySender.isTrusted
        spotlightShortcut = SystemShortcuts.showSpotlight
    }

    /// 打开聚焦里的剪贴板历史：先替用户按聚焦的快捷键，等窗口出来，再按 ⌘4。
    /// 聚焦的窗口已经开着时（再按一次）：只按一次聚焦的快捷键，把它收起来。
    private func showClipboardHistory() {
        refreshSystemStatus()
        guard let spotlightShortcut else {
            Log.info("没法打开粘贴板历史：系统的“显示聚焦搜索”快捷键是关着的")
            return
        }
        guard accessibilityGranted else {
            Log.info("没法打开粘贴板历史：还没有辅助功能授权")
            KeySender.promptForTrust()
            return
        }
        let steps = spotlightIsOpen
            ? [spotlightShortcut]
            : [spotlightShortcut, Self.clipboardKeyInSpotlight]
        // 要替用户按的键如果正好是 Penknife 自己登记的快捷键，会被 Penknife 自己截走，甚至转圈触发。
        guard !entries.contains(where: { entry in steps.contains { entry.combo?.values.contains($0) == true } }) else {
            Log.info("没法打开粘贴板历史：要按的键和 Penknife 里某一项的快捷键相同")
            return
        }
        Task {
            await KeySender.press(steps, gap: .milliseconds(350))
        }
    }

    private var spotlightIsOpen: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Spotlight")
            .contains { OnScreenWindows.exists(ownedBy: $0.processIdentifier, normalLayerOnly: false) }
    }

    // MARK: - 向系统登记

    private func register(_ entry: AppEntry) {
        let id = entry.id
        registrations[id] = HotKeyCenter.shared.update(
            registrations[id], to: entry.combo,
            owner: { String(localized: "打开应用 · \(entry.name)") }
        ) { [weak self] in
            guard let self, let current = self.entries.first(where: { $0.id == id }) else { return }
            self.activate(current)
        }
    }

    // MARK: - 存盘（只存设了快捷键的应用）

    private func loadSaved() -> [AppEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        do {
            return try JSONDecoder().decode([AppEntry].self, from: data)
        } catch {
            Log.info("读取设置文件失败：\(error.localizedDescription)")
            return []
        }
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(entries.filter { $0.combo != nil }).write(to: fileURL, options: .atomic)
        } catch {
            Log.info("保存设置文件失败：\(error.localizedDescription)")
        }
    }
}
