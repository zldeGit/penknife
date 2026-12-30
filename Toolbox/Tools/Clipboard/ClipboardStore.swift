import AppKit
import Carbon.HIToolbox
import CryptoKit
import ImageIO
import Observation

/// "剪贴板历史"这个工具的全部状态：监视剪贴板、保存历史、呼出列表、把选中的条目粘贴出去。
@MainActor
@Observable
final class ClipboardStore {
    /// 历史记录，最近的排在最前面。
    private(set) var items: [ClipboardItem] = []
    /// 呼出列表的快捷键；没设时为 nil。
    private(set) var combo: ShortcutBindings?
    private(set) var registration: HotKeyCenter.Registration?
    /// 暂停记录。暂停时不看剪贴板，已有的历史照常能用。
    private(set) var isPaused = false
    /// 系统是否允许 Penknife 随时读剪贴板。
    private(set) var readAccess: ReadAccess = .ask
    /// 用户是否已经给 Penknife"辅助功能"授权。替用户按 ⌘V 粘贴要用它。
    private(set) var accessibilityGranted = false

    /// 系统对"程序自己去读剪贴板"这件事的三种态度。
    enum ReadAccess {
        /// 始终允许，不询问。
        case alwaysAllow
        /// 每次读都会询问用户（系统的默认态度）。
        case ask
        /// 始终拒绝。
        case alwaysDeny
    }

    static let maxTextItems = 200
    static let maxImageItems = 30
    /// 单条文字超过这么多字符就不记，免得一次复制一个大文件把历史撑爆。
    static let maxTextLength = 200_000
    /// 单张图片超过这么多字节就不记。
    static let maxImageBytes = 40_000_000

    @ObservationIgnored private var timer: Timer?
    /// 上次看到的剪贴板"变化次数"。剪贴板内容每变一次，系统把这个数加一。
    @ObservationIgnored private var lastChangeCount = NSPasteboard.general.changeCount
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// 图片条目的小缩略图，用到时才从磁盘生成。大图本身不留在内存里。
    @ObservationIgnored private var thumbnails: [UUID: NSImage] = [:]
    @ObservationIgnored private lazy var panel = ClipboardPanel(store: self)

    @ObservationIgnored private let historyURL: URL
    @ObservationIgnored private let settingsURL: URL
    @ObservationIgnored private let imagesDirectory: URL

    private struct Settings: Codable {
        var combo: ShortcutBindings?
        var isPaused = false
    }

    init() {
        let directory = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Toolbox", isDirectory: true)
        historyURL = directory.appendingPathComponent("clipboard-history.json")
        settingsURL = directory.appendingPathComponent("clipboard.json")
        imagesDirectory = directory.appendingPathComponent("clipboard", isDirectory: true)

        if let data = try? Data(contentsOf: settingsURL),
           let settings = try? JSONDecoder().decode(Settings.self, from: data) {
            combo = settings.combo
            isPaused = settings.isPaused
        }
        loadHistory()
        refreshStatus()
        register()
        // 别处声明某段内容是密钥时（例如保存 AI 密钥），把历史里和它相同的条目删掉，并马上存盘。
        PasteboardGuard.onForget { [weak self] secret in
            self?.forget(secret)
        }
        if !isPaused {
            startTimer()
        }

        // 历史是攒一小会儿再存盘的（见 scheduleSave）。退出前把还没存的那一次补上。
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.saveHistoryNow()
            }
        }
    }

    // MARK: - 监视剪贴板

    /// 系统没有"剪贴板变了"的通知，只能隔一会儿看一眼。
    /// 每次只比较一个整数（变化次数），这个数变了才去读内容，所以平时几乎不占资源。
    private func startTimer() {
        timer?.invalidate()
        // 从现在开始算，暂停期间或启动之前复制的东西不补记。
        lastChangeCount = NSPasteboard.general.changeCount
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            // 定时器挂在主线程上，回调也在主线程。
            MainActor.assumeIsolated {
                self?.checkPasteboard()
            }
        }
        // 允许系统把触发时间前后挪一点，和别的定时任务凑在一起，省电。
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func checkPasteboard() {
        let pasteboard = NSPasteboard.general
        let changeCount = pasteboard.changeCount
        guard changeCount != lastChangeCount else { return }
        lastChangeCount = changeCount

        // Penknife 自己临时放的内容、密码管理器声明"别记录"的内容，都跳过。
        guard !PasteboardGuard.shouldSkip(pasteboard) else { return }
        record(from: pasteboard)
    }

    private func record(from pasteboard: NSPasteboard) {
        let types = pasteboard.types ?? []
        // 在访达里复制文件时，剪贴板里放的是文件的位置。这类不记：记下来的只会是文件名或图标，没有用处。
        guard !types.contains(.fileURL) else { return }

        let hasImage = types.contains(.png) || types.contains(.tiff)
        let string = pasteboard.string(forType: .string) ?? ""
        let hasText = !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        // 文字和图片同时存在时要判断用户复制的到底是哪个：
        // - 表格、文档类软件复制文字时，会顺带附一张"长什么样"的图。这时要的是文字。
        // - 浏览器里"拷贝图像"时，会顺带附上图片的网址。这时要的是图。
        // 所以：附带的文字只是一个网址，就按图片记；其他情况按文字记。
        if hasText, !(hasImage && isBareURL(string)) {
            guard string.count <= Self.maxTextLength else { return }
            addText(string)
            return
        }

        if hasImage,
           let data = pasteboard.data(forType: .png) ?? pngData(fromTIFF: pasteboard.data(forType: .tiff)) {
            guard data.count <= Self.maxImageBytes else { return }
            addImage(data)
        }
    }

    /// 整段文字是不是只有一个网址（没有空格和换行）。
    private func isBareURL(_ string: String) -> Bool {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace) else { return false }
        return ["http://", "https://", "file://", "data:"].contains { trimmed.hasPrefix($0) }
    }

    private func pngData(fromTIFF data: Data?) -> Data? {
        guard let data, let bitmap = NSBitmapImageRep(data: data) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    // MARK: - 增删改

    /// 记一条文字。同样的内容已经有了，就把原来那条挪到最上面，不重复记。
    @discardableResult
    func addText(_ text: String) -> ClipboardItem {
        var item = ClipboardItem(kind: .text, text: text)
        if let index = items.firstIndex(where: { $0.kind == .text && $0.text == text }) {
            let existing = items.remove(at: index)
            item.id = existing.id
            item.isPinned = existing.isPinned
        }
        items.insert(item, at: 0)
        trim()
        scheduleSave()
        return item
    }

    private func addImage(_ data: Data) {
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if let index = items.firstIndex(where: { $0.kind == .image && $0.imageHash == hash }) {
            // 同一张图又复制了一遍：挪到最上面。
            var existing = items.remove(at: index)
            existing.date = Date()
            items.insert(existing, at: 0)
            scheduleSave()
            return
        }

        var item = ClipboardItem(kind: .image, imageHash: hash)
        let fileName = item.id.uuidString + ".png"
        do {
            try FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
            try data.write(to: imagesDirectory.appendingPathComponent(fileName), options: .atomic)
        } catch {
            Log.info("保存剪贴板图片失败：\(error.localizedDescription)")
            return
        }
        item.imageFileName = fileName
        if let bitmap = NSBitmapImageRep(data: data) {
            item.pixelWidth = bitmap.pixelsWide
            item.pixelHeight = bitmap.pixelsHigh
        }
        items.insert(item, at: 0)
        trim()
        scheduleSave()
    }

    func togglePin(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isPinned.toggle()
        scheduleSave()
    }

    func remove(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        deleteFiles(of: items.remove(at: index))
        scheduleSave()
    }

    /// 清空历史。keepPinned 为 true 时置顶的条目留着。
    /// 删掉内容和这段密钥相同的条目。历史文件是不加密的普通文件，密钥不能留在里面。
    private func forget(_ secret: String) {
        let matches = items.filter {
            $0.kind == .text && $0.text?.trimmingCharacters(in: .whitespacesAndNewlines) == secret
        }
        guard !matches.isEmpty else { return }
        for item in matches {
            remove(item.id)
        }
        saveHistoryNow()
    }

    func clear(keepPinned: Bool) {
        let removed = items.filter { !(keepPinned && $0.isPinned) }
        items.removeAll { !(keepPinned && $0.isPinned) }
        removed.forEach(deleteFiles)
        scheduleSave()
    }

    /// 超出条数上限时，从最旧的开始删。置顶的不删，也不占名额。
    private func trim() {
        func removeOldest(of kind: ClipboardItem.Kind, limit: Int) {
            var kept = 0
            var removed: [ClipboardItem] = []
            items.removeAll { item in
                guard item.kind == kind, !item.isPinned else { return false }
                kept += 1
                if kept > limit {
                    removed.append(item)
                    return true
                }
                return false
            }
            removed.forEach(deleteFiles)
        }
        removeOldest(of: .text, limit: Self.maxTextItems)
        removeOldest(of: .image, limit: Self.maxImageItems)
    }

    private func deleteFiles(of item: ClipboardItem) {
        thumbnails[item.id] = nil
        if let url = imageURL(of: item) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - 图片

    private func imageURL(of item: ClipboardItem) -> URL? {
        item.imageFileName.map { imagesDirectory.appendingPathComponent($0) }
    }

    /// 图片条目的小缩略图。第一次用到时从磁盘读出来缩小，之后留在内存里复用。
    func thumbnail(for item: ClipboardItem) -> NSImage? {
        if let cached = thumbnails[item.id] {
            return cached
        }
        guard let url = imageURL(of: item),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else { return nil }
        // 让系统直接解码出一张小图，不把整张大图读进内存。
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 240,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let thumbnail = NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
        thumbnails[item.id] = thumbnail
        return thumbnail
    }

    // MARK: - 呼出列表

    func setCombo(_ combo: ShortcutBindings?) {
        self.combo = combo
        saveSettings()
        register()
    }

    private func register() {
        registration = HotKeyCenter.shared.update(registration, to: combo, owner: { String(localized: "剪贴板历史") }) { [weak self] in
            self?.togglePanel()
        }
    }

    /// 列表开着就关掉，关着就打开。
    func togglePanel() {
        if panel.isVisible {
            panel.close()
        } else {
            refreshStatus()
            panel.show()
        }
    }

    // MARK: - 粘贴

    /// 把一条记录粘贴到用户正在用的应用里。
    func paste(_ item: ClipboardItem) {
        guard write(item) else {
            Toast.show("这张图片的文件找不到了", seconds: 2.5)
            return
        }
        // 这条记录挪到最上面：刚用过的最可能马上再用。
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            var used = items.remove(at: index)
            used.date = Date()
            items.insert(used, at: 0)
            scheduleSave()
        }

        panel.close()
        guard KeySender.isTrusted else {
            Toast.show("已放进剪贴板，按 ⌘V 粘贴", seconds: 2.5)
            return
        }
        Task {
            // 等列表关掉、原来的应用重新接收按键，再替用户按 ⌘V。
            try? await Task.sleep(for: .milliseconds(120))
            await KeySender.press(
                [KeyCombo(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey))], gap: .zero
            )
        }
    }

    /// 把转换工具算出来的结果放进剪贴板，并作为一条新记录进入历史。
    @discardableResult
    func adopt(_ text: String) -> ClipboardItem {
        let item = addText(text)
        write(item)
        return item
    }

    /// 把一条记录的内容写进系统剪贴板。图片文件丢了时返回 false。
    ///
    /// 这次写入是 Penknife 自己造成的，不能让监视的那一头再把它当成"用户新复制的东西"读一遍：
    /// 所以写完立刻把"上次看到的变化次数"更新成最新值，并向 PasteboardGuard 登记。
    /// 记录在历史里的位置由调用方自己调整（见 paste 和 addText）。
    @discardableResult
    private func write(_ item: ClipboardItem) -> Bool {
        let pasteboard = NSPasteboard.general
        switch item.kind {
        case .text:
            pasteboard.clearContents()
            pasteboard.setString(item.text ?? "", forType: .string)
        case .image:
            guard let url = imageURL(of: item), let data = try? Data(contentsOf: url) else { return false }
            let pasteboardItem = NSPasteboardItem()
            pasteboardItem.setData(data, forType: .png)
            pasteboard.clearContents()
            pasteboard.writeObjects([pasteboardItem])
        }
        lastChangeCount = pasteboard.changeCount
        PasteboardGuard.ignore(changeCount: pasteboard.changeCount)
        return true
    }

    // MARK: - 暂停和授权状态

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        saveSettings()
        if paused {
            stopTimer()
        } else {
            startTimer()
        }
    }

    /// 重新读取两项授权状态。打开设置页、打开列表、窗口回到最前面时调用。
    func refreshStatus() {
        accessibilityGranted = KeySender.isTrusted
        switch NSPasteboard.general.accessBehavior {
        case .alwaysAllow: readAccess = .alwaysAllow
        case .alwaysDeny: readAccess = .alwaysDeny
        default: readAccess = .ask
        }
    }

    // MARK: - 存盘

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL) else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let loaded = try decoder.decode([ClipboardItem].self, from: data)
            // 图片文件被手动删掉的条目不要了。
            items = loaded.filter { item in
                guard item.kind == .image else { return item.text != nil }
                guard let url = imageURL(of: item) else { return false }
                return FileManager.default.fileExists(atPath: url.path)
            }
        } catch {
            Log.info("读取剪贴板历史失败：\(error.localizedDescription)")
        }
    }

    /// 历史变了之后过 1 秒再存盘。连着复制好几样东西时只写一次文件，不是每次都写。
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveHistoryNow()
        }
    }

    private func saveHistoryNow() {
        saveTask?.cancel()
        saveTask = nil
        do {
            try FileManager.default.createDirectory(
                at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(items).write(to: historyURL, options: .atomic)
        } catch {
            Log.info("保存剪贴板历史失败：\(error.localizedDescription)")
        }
    }

    private func saveSettings() {
        do {
            try FileManager.default.createDirectory(
                at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(Settings(combo: combo, isPaused: isPaused))
                .write(to: settingsURL, options: .atomic)
        } catch {
            Log.info("保存剪贴板设置失败：\(error.localizedDescription)")
        }
    }
}
