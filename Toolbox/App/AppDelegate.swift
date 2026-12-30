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
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var mainWindow: NSWindow?
    private var stores: ToolStores?
    private var sleepMenu: SleepMenu?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let stores = ToolStores()
        self.stores = stores

        setUpMainMenu()
        setUpStatusItem()

        // 第一次用、还什么都没设置时，直接把窗口打开。
        if !stores.appLauncher.hasAnyCombo {
            showMainWindow()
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
        item.button?.image = NSImage(
            systemSymbolName: "wrench.and.screwdriver.fill", accessibilityDescription: "工具箱"
        )

        let menu = NSMenu()
        menu.addItem(withTitle: "打开工具箱…", action: #selector(showMainWindow), keyEquivalent: "")
            .target = self
        menu.addItem(withTitle: "截图", action: #selector(startScreenshot), keyEquivalent: "")
            .target = self
        menu.addItem(withTitle: "剪贴板历史", action: #selector(showClipboardHistory), keyEquivalent: "")
            .target = self
        menu.addItem(withTitle: "显示按键（开/关）", action: #selector(toggleKeystrokes), keyEquivalent: "")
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
        menu.addItem(
            withTitle: "退出工具箱", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"
        )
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
            withTitle: "退出工具箱", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // 有了这组菜单，搜索框里才能用 ⌘C、⌘V、⌘A 这些键。
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(
            withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"
        )
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(
            withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"
        )
        windowMenu.addItem(
            withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"
        )
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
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
            window.title = "工具箱"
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
