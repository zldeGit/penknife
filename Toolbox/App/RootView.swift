import SwiftUI

/// 工具合集里的每一个工具。以后加新工具：在这里加一项，在 ToolStores 里加它的状态，再在 RootView 里接上它的界面。
enum Tool: String, CaseIterable, Identifiable {
    case appLauncher
    case screenshot
    case clipboard
    case windowManager
    case textAI
    case inputDevices
    case sleep

    var id: String { rawValue }

    var title: String {
        switch self {
        case .appLauncher: String(localized: "快捷键打开应用")
        case .screenshot: String(localized: "截图")
        case .clipboard: String(localized: "剪贴板历史")
        case .windowManager: String(localized: "窗口管理")
        case .textAI: String(localized: "AI 助手")
        case .inputDevices: String(localized: "键盘与鼠标")
        case .sleep: String(localized: "防止休眠")
        }
    }

    /// 侧栏里的图标，和应用图标是同一套。
    var icon: ImageResource {
        switch self {
        case .appLauncher: .toolApps
        case .screenshot: .toolScreenshot
        case .clipboard: .toolClipboard
        case .windowManager: .toolWindows
        case .textAI: .toolAI
        case .inputDevices: .toolInput
        case .sleep: .toolSleep
        }
    }
}

/// 各个工具的状态。应用启动时各建一份，一直用到退出。
@MainActor
struct ToolStores {
    let appLauncher = AppLauncherStore()
    let screenshot = ScreenshotStore()
    let clipboard = ClipboardStore()
    let windowManager = WindowManagerStore()
    let textAI = TextAIStore()
    let inputDevices = InputDevicesStore()
    let sleep = SleepStore()
    let navigation = ToolNavigation()

    init() {
        screenshot.onCaptureStateChange = { [weak inputDevices] active in
            inputDevices?.setScreenshotActive(active)
        }
    }
}

@MainActor @Observable
final class ToolNavigation {
    var selection: Tool? = .appLauncher
}

/// 主窗口：左边是工具列表，右边是选中工具的设置页。
struct RootView: View {
    let stores: ToolStores

    var body: some View {
        @Bindable var navigation = stores.navigation
        NavigationSplitView {
            List(Tool.allCases, selection: $navigation.selection) { tool in
                Label {
                    Text(tool.title)
                } icon: {
                    Image(tool.icon).resizable().frame(width: 20, height: 20)
                }
                .tag(tool)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 260)
            .safeAreaInset(edge: .bottom) {
                Toggle("开机时自动打开", isOn: Binding(
                    get: { LoginItem.shared.isOn }, set: { LoginItem.shared.set($0) }
                ))
                .toggleStyle(.checkbox)
                .font(.callout)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { LoginItem.shared.refresh() }
            // 用户在系统设置里改了之后切回来，重新读一次。
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                LoginItem.shared.refresh()
            }
        } detail: {
            switch navigation.selection {
            case .appLauncher, nil:
                AppLauncherView(store: stores.appLauncher)
            case .screenshot:
                ScreenshotView(store: stores.screenshot)
            case .clipboard:
                ClipboardView(store: stores.clipboard)
            case .windowManager:
                WindowManagerView(store: stores.windowManager)
            case .textAI:
                TextAIView(store: stores.textAI)
            case .inputDevices:
                InputDevicesView(store: stores.inputDevices)
            case .sleep:
                SleepView(store: stores.sleep)
            }
        }
        .frame(minWidth: 720, minHeight: 440)
        // 窗口不在最前面了就结束录制，免得快捷键一直处于暂时失效的状态。
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            ShortcutRecorder.shared.stop()
        }
        .onChange(of: navigation.selection) {
            ShortcutRecorder.shared.stop()
        }
    }
}
