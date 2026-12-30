import AppKit
import IOKit.ps
import IOKit.pwr_mgt

/// 只接收硬件事件、执行电源请求。是否应该保持唤醒由上层规则决定。
@MainActor
final class PowerHardware {
    private struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    private var idleHold: IOPMAssertionID?
    private var displayHold: IOPMAssertionID?
    private var powerSource: CFRunLoopSource?
    private var notificationPort: IONotificationPortRef?
    private var lidNotification: io_object_t = 0
    private var wakeNotifications: [NSObjectProtocol] = []
    private var observingDisplays = false
    private var changed: (@MainActor () -> Void)?

    // 每个进程只注册一次。CG 可能在其他线程回调，切回主线程后才访问接收者，
    // 避免注销监听时仍有在途回调持有已经释放的裸指针。
    private static weak var observer: PowerHardware?
    private nonisolated static func notify() {
        DispatchQueue.main.async { observer?.changed?() }
    }

    private nonisolated static let displayChanged: CGDisplayReconfigurationCallBack = { _, flags, _ in
        if !flags.contains(.beginConfigurationFlag) { PowerHardware.notify() }
    }

    func observe(_ changed: @escaping @MainActor () -> Void) throws {
        guard Self.observer == nil else { throw Failure(agentText("已在监听电源变化")) }
        Self.observer = self
        self.changed = changed
        do {
            guard let source = IOPSNotificationCreateRunLoopSource({ _ in PowerHardware.notify() }, nil)?
                .takeRetainedValue() else { throw Failure(agentText("无法监听电源切换")) }
            powerSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)

            let domain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
            guard domain != 0 else { throw Failure(agentText("找不到系统电源服务")) }
            defer { IOObjectRelease(domain) }
            guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
                throw Failure(agentText("无法建立合盖监听"))
            }
            notificationPort = port
            IONotificationPortSetDispatchQueue(port, .main)
            let status = IOServiceAddInterestNotification(port, domain, kIOGeneralInterest, { _, _, message, _ in
                // IOPM.h 的 kIOPMMessageClamshellStateChange 宏不能直接导入 Swift。
                if message == 0xe0034100 { PowerHardware.notify() }
            }, nil, &lidNotification)
            try Self.check(status, agentText("无法监听合盖状态"))

            guard CGDisplayRegisterReconfigurationCallback(Self.displayChanged, nil) == .success else {
                throw Failure(agentText("无法监听显示器变化"))
            }
            observingDisplays = true
            let center = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                         NSWorkspace.screensDidSleepNotification] {
                wakeNotifications.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                    PowerHardware.notify()
                })
            }
        } catch {
            stopObserving()
            throw error
        }
    }

    func stopObserving() {
        if Self.observer === self { Self.observer = nil }
        changed = nil
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
        powerSource = nil
        if lidNotification != 0 { IOObjectRelease(lidNotification) }
        lidNotification = 0
        if let notificationPort { IONotificationPortDestroy(notificationPort) }
        notificationPort = nil
        if observingDisplays { CGDisplayRemoveReconfigurationCallback(Self.displayChanged, nil) }
        observingDisplays = false
        for token in wakeNotifications { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        wakeNotifications.removeAll()
    }

    func read() -> SleepSensors {
        var sensors = SleepSensors(
            ac: onACPower(), closed: property("IOPMrootDomain", kAppleClamshellStateKey),
            external: nil, lit: nil
        )
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        // 无法确认外屏情况时保留 nil，避免错误地熄灭所有屏幕。
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success,
              count > 0, count < ids.count else { return sensors }
        let displays = ids.prefix(Int(count))
        sensors.external = displays.contains { CGDisplayIsBuiltin($0) == 0 }
        if let panel = displays.first(where: { CGDisplayIsBuiltin($0) != 0 }) {
            sensors.lit = CGDisplayIsAsleep(panel) == 0
        }
        return sensors
    }

    private func property(_ service: String, _ key: String) -> Bool? {
        let object = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(service))
        guard object != 0 else { return nil }
        defer { IOObjectRelease(object) }
        return IORegistryEntryCreateCFProperty(object, key as CFString, nil, 0)?.takeRetainedValue() as? Bool
    }

    private func onACPower() -> Bool? {
        // 达到充电上限时仍由外接电源供电；刚拔线时 IOPS 快照可能还没有更新。
        if property("AppleSmartBattery", "ExternalConnected") == false { return false }
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() else { return nil }
        switch type as String {
        case kIOPSACPowerValue: return true
        case kIOPSBatteryPowerValue: return false
        default: return nil
        }
    }

    /// 这个状态和 powerd 共用，热插拔后需要重新写；关闭连接本身不会撤销。
    /// 关之前先问 LidSwitch，系统自己需要它开着时不能关。
    func setLidOverride(_ enabled: Bool) throws {
        let port = IOPMFindPowerManagement(kIOMainPortDefault)
        guard port != 0 else { throw Failure(agentText("无法连接系统电源服务")) }
        defer { IOServiceClose(port) }
        var value: UInt64 = enabled ? 1 : 0
        let result = IOConnectCallScalarMethod(port, UInt32(kPMSetClamshellSleepState), &value, 1, nil, nil)
        try Self.check(result, enabled ? agentText("无法启用合盖唤醒") : agentText("无法恢复合盖睡眠"))
    }

    func setIdleHold(_ enabled: Bool) throws {
        try Self.updateAssertion(&idleHold, enabled, kIOPMAssertPreventUserIdleSystemSleep)
    }

    func setDisplayHold(_ enabled: Bool) throws {
        try Self.updateAssertion(&displayHold, enabled, kIOPMAssertPreventUserIdleDisplaySleep)
    }

    private static func updateAssertion(_ id: inout IOPMAssertionID?, _ enabled: Bool, _ type: String) throws {
        if enabled, id == nil {
            var newID: IOPMAssertionID = 0
            let status = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     agentText("Penknife 保持唤醒") as CFString, &newID)
            try check(status, agentText("无法保持唤醒"))
            id = newID
        } else if !enabled, let oldID = id {
            let status = IOPMAssertionRelease(oldID)
            if status != kIOReturnNotFound { try check(status, agentText("无法解除保持唤醒")) }
            id = nil
        }
    }

    private static func check(_ status: IOReturn, _ message: String) throws {
        if status != kIOReturnSuccess { throw Failure(agentText("\(message)（\(String(format: "0x%08x", status))）")) }
    }

    func sleepDisplay() throws { try request("displaysleepnow") }
    func sleepSystem() throws { try request("sleepnow") }

    private func request(_ command: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = [command]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(agentText("系统未接受 \(command) 请求（\(process.terminationStatus)）"))
        }
    }
}
