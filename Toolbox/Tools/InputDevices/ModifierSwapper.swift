import AppKit
import IOKit
import IOKit.hidsystem

/// 每把键盘单独写入系统改键表，不拦截按键。设备连接、断开、唤醒时刷新列表。
@MainActor
final class ModifierSwapper {
    private struct Service {
        let id: UInt64
        let client: IOHIDServiceClient
        let keyboard: KeyboardDevice
    }

    /// 上一次按哪个改法写的。切换应用时改法没变就不用动键盘。
    private var current: ModifierMapping?
    private var rules = KeyboardSwapRules()
    /// services 里的接口都依附于这个连接，要和它们一起更换。
    private var client: IOHIDEventSystemClient?
    private var services: [Service] = []
    private var observers: [NSObjectProtocol] = []
    private var pendingApply: Task<Void, Never>?
    private var pendingRefresh: Task<Void, Never>?
    private var notifyPort: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    // 只记录本次连接中 Penknife 改过的接口。关闭开关或退出时还原这些接口原有的映射。
    private var originals: [UInt64: [[String: Int]]] = [:]

    var onKeyboardsChanged: () -> Void = {}
    var onWriteFailures: (Set<String>) -> Void = { _ in }
    private(set) var hasKarabinerKeyboard = false

    func startObserving() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.current != self.rules.mapping(in: self.frontmostApp) else { return }
                self.scheduleApply()
            }
        })
        observers.append(center.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.devicesChanged() }
        })

        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, .main)
        for notification in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(
                port, notification, IOServiceMatching("IOHIDEventService"),
                keyboardServicesChanged, Unmanaged.passUnretained(self).toOpaque(), &iterator
            )
            guard result == KERN_SUCCESS else {
                Log.info("注册键盘连接通知失败：\(result)")
                continue
            }
            iterators.append(iterator)
            Self.drain(iterator)
        }
    }

    func stop() {
        pendingRefresh?.cancel()
        pendingApply?.cancel()
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers.removeAll()
        for iterator in iterators { IOObjectRelease(iterator) }
        iterators.removeAll()
        if let notifyPort { IONotificationPortDestroy(notifyPort) }
        notifyPort = nil
        for service in services where originals[service.id] != nil {
            _ = write(nil, to: service)
        }
        services.removeAll()
        originals.removeAll()
    }

    fileprivate static func drain(_ iterator: io_iterator_t) {
        while case let object = IOIteratorNext(iterator), object != 0 { IOObjectRelease(object) }
    }

    fileprivate func devicesChanged() {
        // 同一个接收器可能连续注册几个接口，等系统准备好再统一读列表。切换应用不会取消刷新。
        pendingRefresh?.cancel()
        pendingRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.onKeyboardsChanged()
        }
    }

    // MARK: - 键盘列表

    func connectedKeyboards() -> [KeyboardDevice] {
        // 系统只在新建连接时读一次接口列表，之后不再更新。沿用旧连接，键盘重连后会一直写到已断开的接口上。
        let freshClient = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        let all = IOHIDEventSystemClientCopyServices(freshClient) as? [IOHIDServiceClient] ?? []
        hasKarabinerKeyboard = false
        services = all.compactMap { service in
            guard IOHIDServiceClientConformsTo(service, 1, 6) != 0,
                  let registryID = IOHIDServiceClientGetRegistryID(service) as? NSNumber else { return nil }
            func property(_ key: String) -> CFTypeRef? {
                IOHIDServiceClientCopyProperty(service, key as CFString)
            }
            let name = property("Product") as? String ?? String(localized: "未命名键盘")
            if name.localizedCaseInsensitiveContains("Karabiner") {
                hasKarabinerKeyboard = true
                return nil
            }
            let transport = property("Transport") as? String ?? ""
            guard transport != "Virtual", property("HIDVirtualDevice") as? Bool != true else { return nil }

            // 蓝牙设备的物理标识有时只在注册表上，键盘服务不直接提供。
            let id = registryID.uint64Value
            let entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(id))
            defer { if entry != 0 { IOObjectRelease(entry) } }
            func identifier(_ key: String) -> String? {
                if let value = property(key) as? String { return value }
                guard entry != 0 else { return nil }
                return IORegistryEntryCreateCFProperty(
                    entry, key as CFString, kCFAllocatorDefault, 0
                )?.takeRetainedValue() as? String
            }
            let device = KeyboardDevice(
                name: name, isBuiltIn: (property("Built-In") as? Int ?? 0) != 0,
                vendorID: property("VendorID") as? Int ?? 0, productID: property("ProductID") as? Int ?? 0,
                serial: identifier("SerialNumber"), physicalID: identifier("PhysicalDeviceUniqueID"),
                transport: transport, location: property("LocationID") as? Int ?? 0
            )
            return Service(id: id, client: service, keyboard: device)
        }
        client = freshClient
        let connected = Set(services.map(\.id))
        originals = originals.filter { connected.contains($0.key) }
        return KeyboardDevice.list(services.map(\.keyboard))
    }

    // MARK: - 切换规则

    func update(_ rules: KeyboardSwapRules) {
        self.rules = rules
        scheduleApply()
    }

    private var frontmostApp: String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

    private func scheduleApply() {
        pendingApply?.cancel()
        current = rules.mapping(in: frontmostApp)
        guard !originals.isEmpty || current != nil else {
            onWriteFailures([])
            return
        }
        // 用 ⌘Tab 切应用时先等修饰键松开，避免系统收到不同的按下键和松开键。
        pendingApply = Task { [weak self] in
            while !Task.isCancelled, !CGEventSource.flagsState(.hidSystemState)
                .intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty {
                try? await Task.sleep(for: .milliseconds(30))
            }
            guard !Task.isCancelled, let self else { return }
            let app = self.frontmostApp
            self.current = self.rules.mapping(in: app)
            var failures = Set<String>()
            for service in self.services {
                let mapping = self.rules.mapping(for: service.keyboard, in: app)
                if !self.write(mapping, to: service) { failures.insert(service.keyboard.id) }
            }
            self.onWriteFailures(failures)
        }
    }

    // MARK: - 写入系统改键表，只动修饰键

    private static let sourceKey = "HIDKeyboardModifierMappingSrc"
    private static let destinationKey = "HIDKeyboardModifierMappingDst"
    private static let modifierUsages = Set(ShortcutModifier.allCases.flatMap(\.keyboardUsages))

    /// mapping 为 nil 时恢复成我们改之前的样子。
    private func write(_ mapping: ModifierMapping?, to service: Service) -> Bool {
        guard mapping != nil || originals[service.id] != nil else { return true }
        let key = kIOHIDUserKeyUsageMapKey as CFString
        let current = IOHIDServiceClientCopyProperty(service.client, key) as? [[String: Int]] ?? []
        func isModifier(_ entry: [String: Int]) -> Bool {
            entry[Self.sourceKey].map(Self.modifierUsages.contains) ?? false
        }
        let modifiers = current.filter { isModifier($0) }
        // 用户自己或别的软件原来就改过的修饰键，这次没涉及到的照样保留。
        let original = originals[service.id] ?? modifiers
        let table = (mapping?.table ?? []).map { [Self.sourceKey: $0.source, Self.destinationKey: $0.target] }
        let changed = Set(table.compactMap { $0[Self.sourceKey] })
        let replacement = table + original.filter { !changed.contains($0[Self.sourceKey] ?? 0) }
        if modifiers != replacement {
            let full = current.filter { !isModifier($0) } + replacement
            guard IOHIDServiceClientSetProperty(service.client, key, full as CFArray) else { return false }
        }
        originals[service.id] = mapping == nil ? nil : original
        return true
    }
}

private func keyboardServicesChanged(_ info: UnsafeMutableRawPointer?, _ iterator: io_iterator_t) {
    guard let info else { return }
    nonisolated(unsafe) let pointer = info
    MainActor.assumeIsolated {
        ModifierSwapper.drain(iterator)
        Unmanaged<ModifierSwapper>.fromOpaque(pointer).takeUnretainedValue().devicesChanged()
    }
}
