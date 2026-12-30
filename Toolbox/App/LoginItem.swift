import Observation
import ServiceManagement

/// 开机（登录系统）时自动打开 Penknife。默认关，由用户自己打开。
/// 开关状态由系统保管，用户也能在“系统设置 › 登录项与扩展”里改，所以每次显示前都重新读一次。
@MainActor
@Observable
final class LoginItem {
    static let shared = LoginItem()

    private(set) var isOn = false

    private let pathKey = "loginItem.registeredPath"

    private init() {
        refresh()
        // 应用改过名或挪过位置：系统登记的还是旧地方，撤掉重新登记。
        if SMAppService.mainApp.status == .enabled,
           UserDefaults.standard.string(forKey: pathKey) != Bundle.main.bundlePath {
            Task {
                try? await SMAppService.mainApp.unregister()
                set(true)
            }
        }
    }

    func refresh() {
        // 等用户批准时也算已打开，否则开关会自己弹回去，看起来像没点上。
        let status = SMAppService.mainApp.status
        isOn = status == .enabled || status == .requiresApproval
    }

    func set(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
                UserDefaults.standard.set(Bundle.main.bundlePath, forKey: pathKey)
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            Log.info("修改开机自动打开失败：\(error.localizedDescription)")
            // 用户以前在系统设置里关掉过时，这里会报错，但登记本身已经在等批准，下面会带用户过去。
            if SMAppService.mainApp.status != .requiresApproval {
                Toast.show("没能修改开机自动打开：\(error.localizedDescription)", seconds: 4)
            }
        }
        refresh()
        if on, SMAppService.mainApp.status == .requiresApproval {
            Toast.show("请在“登录项与扩展”里允许 Penknife。", seconds: 4)
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}
