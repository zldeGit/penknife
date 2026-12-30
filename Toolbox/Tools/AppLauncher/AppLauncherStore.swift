import AppKit
import Observation

/// "快捷键打开应用"这个工具的全部状态：应用列表、存盘、向系统登记快捷键。
@MainActor
@Observable
final class AppLauncherStore {
    /// 本机已安装的全部应用（自动扫描得到），按名称排序。设过快捷键的带着它的快捷键。
    private(set) var entries: [AppEntry] = []
    private(set) var registrations: [String: HotKeyCenter.Registration] = [:]
    @ObservationIgnored private let fileURL: URL

    init() {
        let directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Toolbox", isDirectory: true)
        fileURL = directory.appendingPathComponent("app-launcher.json")
        entries = loadSaved()
        refreshInstalledApps()
        for entry in entries where entry.combo != nil { register(entry) }
    }

    // MARK: - 应用列表

    /// 重新扫描已安装的应用。每次打开窗口时调用，新装的应用会自动出现在列表里。
    func refreshInstalledApps() {
        let combos = Dictionary(
            entries.compactMap { entry in entry.combo.map { (entry.id, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        var merged = InstalledApps.scan()
        let scannedIDs = Set(merged.map(\.id))
        for index in merged.indices {
            merged[index].combo = combos[merged[index].id]
        }
        // 设过快捷键、但这次没扫到的应用（例如装在别的位置）继续保留，快捷键不丢。
        merged += entries.filter { $0.combo != nil && !scannedIDs.contains($0.id) }
        merged.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        entries = merged
    }

    /// 给某个应用设快捷键；传 nil 是清掉。
    func setCombo(_ combo: ShortcutBindings?, for id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].combo = combo
        save()
        register(entries[index])
    }

    // MARK: - 快捷键按下后做的事

    /// 应用没开就启动它；已经开着就把它切到最前面；已经在最前面了（再按一次）就把它隐藏。
    func launch(_ entry: AppEntry) {
        let url = entry.resolvedURL
        let name = entry.name

        if let front = NSWorkspace.shared.frontmostApplication,
           isSameApp(front, as: entry, at: url),
           // 应用在最前面但一个窗口都没有（例如窗口被关掉了）时不隐藏，走下面的"打开"，让它把窗口重新开出来。
           OnScreenWindows.exists(ownedBy: front.processIdentifier) {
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

    // MARK: - 向系统登记

    private func register(_ entry: AppEntry) {
        let id = entry.id
        registrations[id] = HotKeyCenter.shared.update(
            registrations[id], to: entry.combo,
            owner: { String(localized: "打开应用 · \(entry.name)") }
        ) { [weak self] in
            guard let self, let current = self.entries.first(where: { $0.id == id }) else { return }
            self.launch(current)
        }
    }

    // MARK: - 存盘（只存设了快捷键的应用）

    private func loadSaved() -> [AppEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        do {
            // 0.2.0 以前的版本能给“系统的粘贴板历史”设快捷键，它没有路径。这个功能去掉了，存着的那一条跳过。
            return try JSONDecoder().decode([AppEntry].self, from: data).filter { !$0.path.isEmpty }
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
