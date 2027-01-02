import AppKit
import Carbon.HIToolbox
import Observation

/// "截图"这个工具的全部状态：快捷键、授权情况，以及截完图后的复制、贴图、保存。
@MainActor
@Observable
final class ScreenshotStore {
    /// 触发截图的快捷键；没设时为 nil。
    private(set) var combo: ShortcutBindings?
    private(set) var registration: HotKeyCenter.Registration?
    /// 用户是否已经给 Penknife"屏幕录制"授权。没有它截不到其他应用的窗口。
    private(set) var screenRecordingGranted = false
    /// 用户是否已经给 Penknife"辅助功能"授权。有它才能自动框选窗口里面的区域，没有时只能框到整个窗口。
    private(set) var elementDetectionAvailable = false

    /// 保存截图的文件夹："图片"文件夹下的"截图"，英文界面下是 Screenshots。
    /// 以前已经有"截图"文件夹、后来换成英文界面的，继续用原来那个，免得截图分在两处。
    static let saveDirectory: URL = {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        let folder = pictures.appendingPathComponent(
            String(localized: "screenshot.folder", defaultValue: "截图"), isDirectory: true
        )
        let original = pictures.appendingPathComponent("截图", isDirectory: true)  // 旧文件夹的真名，不翻译
        let files = FileManager.default
        return !files.fileExists(atPath: folder.path) && files.fileExists(atPath: original.path) ? original : folder
    }()
    /// 界面上显示的保存位置，例如"图片/截图"。
    static var saveLocation: String { String(localized: "图片/\(saveDirectory.lastPathComponent)") }

    @ObservationIgnored private let overlay = SelectionOverlay()
    /// 刚截完、用户还没选怎么处理的那张图。它已经原地显示在屏幕上，等用户在按钮条里做选择。
    @ObservationIgnored private var pendingPreview: NSWindow?
    /// 从定格屏幕到结束框选，暂停鼠标光圈，避免把它一起截进去。
    @ObservationIgnored var onCaptureStateChange: ((Bool) -> Void)?
    @ObservationIgnored private var isCapturing = false {
        didSet { onCaptureStateChange?(isCapturing) }
    }
    @ObservationIgnored private let actionPanel = CaptureActionPanel()
    @ObservationIgnored private let pinnedImages = PinnedImages()
    @ObservationIgnored private let askAIPanel = AskAIPanel()
    /// 把图贴进 AI 软件的输入框。
    @ObservationIgnored let chat = ChatSender()
    /// 已经选了发到 AI 对话，正在等回车键松开。
    @ObservationIgnored private var isWaitingToSend = false
    @ObservationIgnored private let settingsURL: URL

    private struct Settings: Codable {
        var combo: ShortcutBindings?
        /// 不往哪些 AI 软件里发图。以前的设置文件里没有这一项。
        var chatAppsOff: [String]?
    }

    init() {
        settingsURL = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Toolbox", isDirectory: true)
            .appendingPathComponent("screenshot.json")
        if let data = try? Data(contentsOf: settingsURL),
           let settings = try? JSONDecoder().decode(Settings.self, from: data) {
            combo = settings.combo
            chat.turnedOff = Set(settings.chatAppsOff ?? [])
        }
        refreshPermission()
        register()
    }

    // MARK: - 快捷键

    func setCombo(_ combo: ShortcutBindings?) {
        self.combo = combo
        saveSettings()
        register()
    }

    private func register() {
        registration = HotKeyCenter.shared.update(registration, to: combo, owner: { String(localized: "截图") }) { [weak self] in
            self?.startCapture()
        }
    }

    /// 设置页里打开或关掉某个 AI 软件。
    func setChatApp(_ id: String, isOn: Bool) {
        if isOn { chat.turnedOff.remove(id) } else { chat.turnedOff.insert(id) }
        saveSettings()
    }

    private func saveSettings() {
        do {
            try FileManager.default.createDirectory(
                at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let settings = Settings(combo: combo, chatAppsOff: chat.turnedOff.sorted())
            try encoder.encode(settings).write(to: settingsURL, options: .atomic)
        } catch {
            Log.info("保存截图设置失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 授权

    func refreshPermission() {
        screenRecordingGranted = CGPreflightScreenCaptureAccess()
        elementDetectionAvailable = ElementDetector.isAvailable
    }

    /// 让系统弹出授权提示，并打开系统设置里的对应页面。
    func requestPermission() {
        CGRequestScreenCaptureAccess()
        KeySender.openScreenRecordingSettings()
    }

    // MARK: - 截图

    /// 开始框选截图。松开鼠标后，截下来的图原地留在屏幕上，旁边出现按钮条让用户选怎么处理。
    func startCapture() {
        guard !isCapturing else { return }
        // 这里只检查能否抓屏，辅助功能留到检测窗口内的元素时再查。
        screenRecordingGranted = CGPreflightScreenCaptureAccess()
        guard screenRecordingGranted else {
            // 没授权时系统只会截到桌面背景，看不到任何应用的窗口，所以这里直接拦下并说明原因。
            CGRequestScreenCaptureAccess()
            Toast.show(
                "截图需要“屏幕录制”授权。\n请在 系统设置 › 隐私与安全性 › 屏幕录制 里打开 Penknife，然后退出并重新打开 Penknife。",
                seconds: 6
            )
            return
        }

        // 在关闭旧预览、显示选框或等待系统交图前，把窗口的边界和遮挡顺序一起记下来。
        let layout = SelectionLayout.capture()
        // 上一张图还没选怎么处理就又按了截图：放弃上一张。
        discardPending()

        isCapturing = true
        RegionCapture.freezeScreens { [weak self] screens in
            guard let self else { return }
            guard !screens.isEmpty else {
                self.isCapturing = false
                Toast.show("截图失败，请重试", seconds: 2.5)
                return
            }
            self.overlay.begin(screens: screens, layout: layout) { [weak self] screenshot in
                guard let self else { return }
                self.isCapturing = false
                if let screenshot { self.present(screenshot) }
            }
        }
        // 截图请求已发出，利用等图片的时间留存鼠标附近的界面边界。
        layout.captureElements()
    }

    /// 把刚截的图原地显示出来，并在旁边放上按钮条。
    private func present(_ screenshot: Screenshot) {
        let preview = pinnedImages.pin(
            screenshot,
            onCopy: { [weak self] image in self?.copy(image) },
            onSave: { [weak self] image in self?.save(image) }
        )
        pendingPreview = preview
        pinnedImages.setPending(true, for: preview)
        let state = pinnedImages.annotationState(for: preview) ?? AnnotationState()

        let choose: (CaptureAction) -> Void = { [weak self] action in
            guard let self else { return }
            // 贴图保留可编辑的标注，取消直接丢弃，只有导出时才需要合成整张图。
            let image: Screenshot
            switch action {
            case .pin, .cancel: image = screenshot
            case .copy, .save, .extractText, .askAI, .sendToChat:
                image = self.pinnedImages.rendered(for: preview) ?? screenshot
            }
            self.actionPanel.dismiss()
            self.pinnedImages.setKeyHandler(nil, for: preview)
            self.pinnedImages.setPending(false, for: preview)
            state.tool = nil
            self.pendingPreview = nil
            switch action {
            case .pin:
                // 图已经在原位了，留着不动就是贴图。
                break
            case .copy:
                preview.close()
                self.copy(image)
            case .save:
                preview.close()
                self.save(image)
            case .extractText:
                let anchor = preview.frame
                preview.close()
                self.extractText(from: image, near: anchor)
            case .askAI:
                // 图留在屏幕上，方便对照着看 AI 的回答。
                self.askAI(about: image, near: preview.frame)
            case .sendToChat(let target):
                preview.close()
                self.putOnPasteboard(image)
                self.chat.paste(into: target)
            case .cancel:
                preview.close()
            }
        }
        let undo: () -> Void = { [weak self] in
            self?.pinnedImages.undoAnnotation(for: preview)
        }

        let targets = chat.targets()
        let send: (ChatSender.Target?) -> Void = { [weak self] target in
            guard let self, !self.isWaitingToSend else { return }
            guard let target else {
                Toast.show("没有找到开着的 AI 软件。请先打开 Claude、Codex、Orca 或终端。", seconds: 3)
                return
            }
            self.isWaitingToSend = true
            Task {
                // 按住回车不放，系统会连着发回车。没松开就切过去，会把用户对话里写了一半的话发出去。
                let released = await KeySender.waitForRelease(of: [kVK_Return, kVK_ANSI_KeypadEnter])
                self.isWaitingToSend = false
                // 等的时候用户可能已经放弃了这张图。
                guard released, self.pendingPreview === preview else { return }
                choose(.sendToChat(target))
            }
        }

        actionPanel.show(
            beside: preview, state: state, targets: targets, onAction: choose, onSend: send, onUndo: undo
        )

        // 用户点过图片（拖动它、在上面画标注）之后，接收按键的变成了图片窗口而不是按钮条。
        // 这里让图片窗口也认按钮条上的那些键，这样之后按键照样管用。
        pinnedImages.setKeyHandler({ keyCode in
            switch Int(keyCode) {
            case kVK_ANSI_C: choose(.copy)
            case kVK_ANSI_T: choose(.pin)
            case kVK_ANSI_S: choose(.save)
            case kVK_ANSI_O: choose(.extractText)
            case kVK_ANSI_Q: choose(.askAI)
            case kVK_Return, kVK_ANSI_KeypadEnter: send(targets.first)
            case kVK_ANSI_A: state.tool = state.tool == .arrow ? nil : .arrow
            case kVK_ANSI_R: state.tool = state.tool == .rectangle ? nil : .rectangle
            case kVK_ANSI_M: state.tool = state.tool == .mosaic ? nil : .mosaic
            case kVK_ANSI_Z: undo()
            case kVK_Escape:
                // 正在标注时，Esc 先退出标注；没在标注才是放弃这张图。
                if state.tool != nil {
                    state.tool = nil
                } else {
                    choose(.cancel)
                }
            default: return false
            }
            return true
        }, for: preview)
    }

    /// 把图里的文字识别出来：放进剪贴板，并显示在一个小窗口里方便核对。
    private func extractText(from screenshot: Screenshot, near anchor: NSRect) {
        let image = screenshot.cgImage
        // 识别要一点时间（第一次用可能要十几秒），先给个提示，免得看起来像没反应。
        Toast.show("正在识别文字…", seconds: 30)
        Task {
            do {
                let text = try await TextRecognizer.recognize(image)
                guard !text.isEmpty else {
                    Toast.show("这张图里没有识别到文字", seconds: 2.5)
                    return
                }
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                Toast.show("已提取并复制到剪贴板")
                AIRunner.showText(title: String(localized: "提取的文字（已复制）"), text: text, near: anchor)
            } catch {
                Log.info("提取文字失败：\(error.localizedDescription)")
                Toast.show("提取文字失败：\(error.localizedDescription)", seconds: 4)
            }
        }
    }

    /// 先让用户看到要发的是哪张图、选好要问什么，再发给 AI。回答显示在图旁边的小窗口里。
    private func askAI(about screenshot: Screenshot, near anchor: NSRect) {
        let pixelSize = CGSize(width: screenshot.cgImage.width, height: screenshot.cgImage.height)
        askAIPanel.show(image: screenshot.image, pixelSize: pixelSize, near: anchor) { title, prompt in
            guard let jpeg = ImageForAI.jpeg(from: screenshot.cgImage) else {
                Toast.show("这张图没法转成能发送的格式", seconds: 3)
                return
            }
            AIRunner.ask(
                title: title,
                request: AIRequest(
                    prompt: prompt, text: nil, imageData: jpeg, imageMIMEType: "image/jpeg"
                ),
                near: anchor
            )
        }
    }

    private func discardPending() {
        actionPanel.dismiss()
        askAIPanel.dismiss()
        if let pendingPreview {
            pinnedImages.setKeyHandler(nil, for: pendingPreview)
            pendingPreview.close()
        }
        pendingPreview = nil
    }

    private func copy(_ screenshot: Screenshot) {
        putOnPasteboard(screenshot)
        Toast.show("已复制到剪贴板")
    }

    private func putOnPasteboard(_ screenshot: Screenshot) {
        let item = NSPasteboardItem()
        // 只放 PNG。以前还附带一份 TIFF 格式照顾老软件，但它不压缩，
        // 一张大图要占二十多兆剪贴板内存，是 PNG 的十倍左右，所以去掉了。
        item.setData(screenshot.pngData, forType: .png)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    private func save(_ screenshot: Screenshot) {
        do {
            try FileManager.default.createDirectory(at: Self.saveDirectory, withIntermediateDirectories: true)

            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
            let baseName = String(localized: "截图 \(formatter.string(from: Date()))")

            // 同一秒内存了两张时，后一张加上序号，不覆盖前一张。
            let (data, fileExtension) = smallestEncoding(for: screenshot)
            var fileURL = Self.saveDirectory.appendingPathComponent("\(baseName).\(fileExtension)")
            var index = 2
            while FileManager.default.fileExists(atPath: fileURL.path) {
                fileURL = Self.saveDirectory.appendingPathComponent("\(baseName)-\(index).\(fileExtension)")
                index += 1
            }

            try data.write(to: fileURL)
            Toast.show("已保存到 \(Self.saveLocation)/\(fileURL.lastPathComponent)", seconds: 2.5)
        } catch {
            Log.info("保存截图失败：\(error.localizedDescription)")
            Toast.show("保存失败：\(error.localizedDescription)", seconds: 4)
        }
    }

    /// 保存时按图片内容自动选格式，两种都是任何设备和软件都能打开的：
    /// - 以文字、界面为主的图：PNG。它不损失清晰度，而且这类图 PNG 本来就不大，转成 JPEG 反而更大、文字还会发虚。
    /// - 照片、视频画面、大片渐变的图：JPEG。这类图 PNG 非常大，JPEG 能小到几分之一。
    ///
    /// 做法是两种都压一遍比大小：JPEG 至少比 PNG 小三成才用 JPEG，否则用不损失清晰度的 PNG。
    /// 2026-12-18 用 1600 像素宽的样本量过：文字界面图 PNG 552KB、JPEG 677KB；照片类 PNG 2700KB、JPEG 295KB。
    /// 复制到剪贴板的始终是 PNG，不受这里影响。
    private func smallestEncoding(for screenshot: Screenshot) -> (data: Data, fileExtension: String) {
        // 两份都只在内存里，比完大小后只把胜出的那份写到磁盘。
        let png = screenshot.pngData
        // 0.9 是压缩质量（1 最清晰、文件最大）。
        let jpeg = screenshot.jpegData(quality: 0.9)
        if let jpeg, Double(jpeg.count) <= Double(png.count) * 0.7 {
            return (jpeg, "jpg")
        }
        return (png, "png")
    }

    /// 在访达里打开保存截图的文件夹（还没有就先建出来）。
    func revealSaveDirectory() {
        try? FileManager.default.createDirectory(at: Self.saveDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Self.saveDirectory)
    }
}
