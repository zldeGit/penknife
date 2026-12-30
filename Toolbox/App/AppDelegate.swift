import AppKit
import SwiftUI

@main
@MainActor
enum Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

/// 应用的外壳：菜单栏图标、主窗口，以及各个工具的启动。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var mainWindow: NSWindow?
    private var welcomeWindow: NSWindow?
    private var stores: ToolStores?
    private var sleepMenu: SleepMenu?
    private var loginItem: NSMenuItem?

    /// 引导页还没点过“开始使用”或“先跳过”。中途退出（例如授权后重新打开）时，下次接着显示。
    private static let welcomePendingKey = "welcomePending"

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 设置文件夹不存在，说明这台电脑上从来没用过。要在各个工具启动、建出这个文件夹之前看。
        let isNewUser = !FileManager.default.fileExists(atPath: SleepFiles.directory.path)
        let stores = ToolStores()
        self.stores = stores

        setUpMainMenu()
        setUpStatusItem()

        if isNewUser {
            // 新用户在引导页里点头之前，不记录剪贴板，也不显示鼠标光圈。
            stores.clipboard.setPaused(true)
            stores.inputDevices.change { $0.showsClickFeedback = false }
            UserDefaults.standard.set(true, forKey: Self.welcomePendingKey)
        }
        // 只有引导页会自动弹出，平时都安静地待在菜单栏。
        if UserDefaults.standard.bool(forKey: Self.welcomePendingKey) {
            showWelcome(isNewUser: true)
        }
    }

    /// 应用已经在运行时又被打开一次（例如在访达里双击）：把主窗口调出来。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showMainWindow()
        return true
    }

    /// 关掉窗口后应用继续留在菜单栏，快捷键才能一直生效。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - 菜单栏图标

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(resource: .menuBarIcon)
        icon.accessibilityDescription = "Penknife"
        item.button?.image = icon

        let menu = NSMenu()
        menu.addItem(withTitle: String(localized: "打开 Penknife…"), action: #selector(showMainWindow), keyEquivalent: "")
            .target = self
        menu.addItem(withTitle: String(localized: "截图"), action: #selector(startScreenshot), keyEquivalent: "")
            .target = self
        menu.addItem(withTitle: String(localized: "剪贴板历史"), action: #selector(showClipboardHistory), keyEquivalent: "")
            .target = self
        menu.addItem(withTitle: String(localized: "显示按键（开/关）"), action: #selector(toggleKeystrokes), keyEquivalent: "")
            .target = self
        if let stores {
            let sleepMenu = SleepMenu(store: stores.sleep) { [weak self] in
                self?.stores?.navigation.selection = .sleep
                self?.showMainWindow()
            }
            self.sleepMenu = sleepMenu
            menu.addItem(sleepMenu.item)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "使用引导…"), action: #selector(reopenWelcome), keyEquivalent: "")
            .target = self
        let loginItem = menu.addItem(
            withTitle: String(localized: "开机时自动打开"), action: #selector(toggleLoginItem), keyEquivalent: ""
        )
        loginItem.target = self
        self.loginItem = loginItem
        menu.addItem(
            withTitle: String(localized: "退出 Penknife"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"
        )
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    /// 本应用不在程序坞显示，屏幕顶部也不显示它的菜单，但装上这份菜单后
    /// ⌘W 关窗口、⌘Q 退出这些键在主窗口里才管用。
    private func setUpMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: String(localized: "退出 Penknife"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // 有了这组菜单，搜索框里才能用 ⌘C、⌘V、⌘A 这些键。
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: String(localized: "编辑"))
        editMenu.addItem(withTitle: String(localized: "撤销"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: String(localized: "剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: String(localized: "拷贝"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: String(localized: "粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(
            withTitle: String(localized: "全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"
        )
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: String(localized: "窗口"))
        windowMenu.addItem(
            withTitle: String(localized: "关闭窗口"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"
        )
        windowMenu.addItem(
            withTitle: String(localized: "最小化"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"
        )
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    /// 每次展开菜单时更新勾选状态，用户可能在系统设置里改过。
    func menuNeedsUpdate(_ menu: NSMenu) {
        LoginItem.shared.refresh()
        loginItem?.state = LoginItem.shared.isOn ? .on : .off
    }

    @objc private func toggleLoginItem() {
        LoginItem.shared.set(!LoginItem.shared.isOn)
    }

    @objc private func showClipboardHistory() {
        stores?.clipboard.togglePanel()
    }

    @objc private func toggleKeystrokes() {
        stores?.inputDevices.toggleKeystrokes()
    }

    @objc private func startScreenshot() {
        stores?.screenshot.startCapture()
    }

    // MARK: - 引导页

    @objc private func reopenWelcome() {
        showWelcome(isNewUser: UserDefaults.standard.bool(forKey: Self.welcomePendingKey))
    }

    private func showWelcome(isNewUser: Bool) {
        guard let stores else { return }
        if welcomeWindow == nil {
            let model = Welcome(stores: stores, isNewUser: isNewUser)
            let window = NSWindow(contentViewController: NSHostingController(rootView: WelcomeView(
                model: model,
                onFinish: { [weak self] in
                    let needsAI = model.apply()
                    self?.welcomeWindow?.close()
                    if needsAI {
                        self?.stores?.navigation.selection = .textAI
                        self?.showMainWindow()
                    } else {
                        Toast.show("设置好了。Penknife 在屏幕右上角的菜单栏里。", seconds: 3)
                    }
                },
                onSkip: { [weak self] in
                    self?.welcomeWindow?.close()
                    Toast.show("想用的时候，点菜单栏里的 Penknife 图标。", seconds: 3)
                }
            )))
            window.styleMask = [.titled, .closable]
            window.title = String(localized: "Penknife")
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            welcomeWindow = window
        }
        NSApp.activate()
        welcomeWindow?.makeKeyAndOrderFront(nil)
    }

    /// 引导页关掉（包括直接点左上角关闭，等于跳过）后不再自动出现。
    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === welcomeWindow else { return }
        UserDefaults.standard.removeObject(forKey: Self.welcomePendingKey)
        ShortcutRecorder.shared.stop()
        welcomeWindow = nil
    }

    // MARK: - 主窗口

    @objc private func showMainWindow() {
        guard let stores else { return }

        if mainWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 760, height: 480),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = String(localized: "Penknife")
            window.contentViewController = NSHostingController(
                rootView: RootView(stores: stores)
            )
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 760, height: 480))
            window.center()
            window.setFrameAutosaveName("MainWindow")
            mainWindow = window
        }

        // 不在程序坞显示的应用，窗口不会自己跑到最前面，要手动激活。
        NSApp.activate()
        mainWindow?.makeKeyAndOrderFront(nil)
    }
}
