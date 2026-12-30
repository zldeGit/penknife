import AppKit

/// 只在展开菜单时刷新当前供电、剩余时间和勾选项。
@MainActor
final class SleepMenu: NSObject, NSMenuDelegate {
    let item = NSMenuItem(title: String(localized: "防止休眠"), action: nil, keyEquivalent: "")
    private let store: SleepStore
    private let showSettings: () -> Void

    init(store: SleepStore, showSettings: @escaping () -> Void) {
        self.store = store
        self.showSettings = showSettings
        super.init()
        let menu = NSMenu(title: item.title)
        menu.delegate = self
        item.submenu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        store.refresh()
        menu.removeAllItems()
        let end = store.enabled ? store.plan.deadline?.formatted(date: .omitted, time: .shortened) : nil
        let status = store.status
        menu.addItem(withTitle: end.map { String(localized: "\(status) · \($0) 结束") } ?? status,
                     action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: store.enabled ? String(localized: "关闭防休眠") : String(localized: "开启防休眠"),
                     action: #selector(toggle), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "接电时 · \(store.plan.scope.title)"), action: nil, keyEquivalent: "")
        for duration in SleepPlan.Duration.allCases {
            let option = menu.addItem(withTitle: duration.title, action: #selector(start(_:)), keyEquivalent: "")
            option.target = self
            option.tag = duration.rawValue
            option.state = store.enabled && store.plan.duration == duration ? .on : .off
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "防休眠设置…"), action: #selector(openSettings), keyEquivalent: "").target = self
    }

    @objc private func toggle() { store.setEnabled(!store.enabled) }
    @objc private func openSettings() { showSettings() }
    @objc private func start(_ sender: NSMenuItem) {
        guard let duration = SleepPlan.Duration(rawValue: sender.tag) else { return }
        store.setEnabled(true, duration: duration)
    }
}
