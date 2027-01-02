import AppKit
import Carbon.HIToolbox
import Observation

/// 全局快捷键的登记处：不管当前在用哪个应用，按下登记过的组合键都会执行对应动作。
///
/// 不限左右的键盘组合仍向系统登记，不需要授权。指定左右的组合和鼠标按键共用一个按需启停的事件过滤器，
/// 不向 Carbon 占用整个组合，以便未绑定的一侧继续交给前台应用。
@MainActor
@Observable
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    /// 一个动作的各个触发方式独立登记。一个快捷键冲突时，其他快捷键仍然可用。
    struct Registration {
        fileprivate var ids: [KeyCombo: UInt32] = [:]
        fileprivate(set) var failed: Set<KeyCombo> = []
    }

    /// 本应用热键的标记（'TBOX'），用来和别的来源的热键事件区分开。
    fileprivate nonisolated static let signature: OSType = 0x5442_4F58

    @ObservationIgnored private var actions: [UInt32: @MainActor () -> Void] = [:]
    @ObservationIgnored private var combos: [UInt32: KeyCombo] = [:]
    /// 每项登记属于哪个功能，发生冲突时显示给用户。用的时候才取，AI 指令改名后显示的也是新名字。
    @ObservationIgnored private var owners: [UInt32: @MainActor () -> String] = [:]
    @ObservationIgnored private var refs: [UInt32: EventHotKeyRef] = [:]
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var nextID: UInt32 = 1
    @ObservationIgnored private var handlerInstalled = false
    private var sideTap: SideHotKeyTap?
    var sideMonitorAvailable: Bool { sideTap != nil }

    private init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateSideMonitoring() }
        }
    }

    /// 已经占用的组合键，以及占用它的功能。框选期间临时登记的按键没有名字。
    struct Conflict {
        let combo: KeyCombo
        let owner: String?
    }

    func conflict(for combo: KeyCombo, excluding original: KeyCombo?) -> Conflict? {
        combos.first { $0.value != original && $0.value.overlaps(combo) }
            .map { Conflict(combo: $0.value, owner: owners[$0.key]?()) }
    }

    func isRegistered(_ combo: KeyCombo) -> Bool {
        conflict(for: combo, excluding: nil) != nil
    }

    /// 用户主动选择左右时先确认可用，避免用无效的设置覆盖原热键。启动加载时不弹授权提示。
    func prepareForRegistration(_ combo: KeyCombo, replacing original: KeyCombo?) -> Bool {
        guard !combo.isGesture else { return true }
        if combo.needsEventTap { return ensureSideTap() }
        // 从限定切回不限、或从鼠标按键换成键盘时，另一应用可能已占用整个组合。在覆盖旧设置前先试登记。
        guard original?.needsEventTap == true else { return true }
        return isAvailable(combo)
    }

    /// 向系统试登记一次再马上撤掉，看这组按键有没有被别处占用。手势、鼠标按键和限定左右的不向系统登记，不用试。
    func isAvailable(_ combo: KeyCombo) -> Bool {
        guard !combo.isGesture, !combo.needsEventTap else { return true }
        var probe: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode, combo.modifiers, EventHotKeyID(signature: Self.signature, id: 0),
            GetEventDispatcherTarget(), 0, &probe
        )
        if let probe { UnregisterEventHotKey(probe) }
        return status == noErr
    }

    private func ensureSideTap() -> Bool {
        guard KeySender.isTrusted else {
            sideTap?.stop()
            sideTap = nil
            return false
        }
        if sideTap?.ensureEnabled() != true {
            sideTap?.stop()
            sideTap = SideHotKeyTap()
        }
        return sideMonitorAvailable
    }

    private func updateSideMonitoring() {
        let restricted = combos.filter { $0.value.needsEventTap }
        if restricted.isEmpty {
            sideTap?.stop()
            sideTap = nil
        } else if ensureSideTap() {
            sideTap?.update(isSuspended ? [:] : restricted)
        }
    }

    /// 只释放被删掉的绑定。追加键盘快捷键时，已有的三指轻点不会被注销、重新挂载。
    /// owner 是这个功能的名字，例如“截图”，别处录到相同按键时用来提示。
    func update(
        _ previous: Registration?, to bindings: ShortcutBindings?,
        owner: @escaping @MainActor () -> String,
        action: @escaping @MainActor () -> Void
    ) -> Registration? {
        defer { updateSideMonitoring() }
        var registration = Registration()
        if let previous {
            for (combo, id) in previous.ids {
                if bindings?.values.contains(combo) == true {
                    registration.ids[combo] = id
                    actions[id] = action
                    owners[id] = owner
                } else {
                    unregister(id)
                }
            }
        }
        guard let bindings else { return nil }
        for combo in bindings.values where registration.ids[combo] == nil {
            if combo.isValid, let id = register(combo, action: action) {
                registration.ids[combo] = id
                owners[id] = owner
            } else {
                registration.failed.insert(combo)
            }
        }
        return registration
    }

    func unregister(_ registration: Registration) {
        for id in registration.ids.values { unregister(id) }
        updateSideMonitoring()
    }

    /// 只在全屏框选期间临时使用，避免为接收 Esc 和 C 而让前台的下拉终端失焦。
    /// 两个键必须都可用，否则全部撤回，改用框选窗口接收按键。
    func registerSelectionKeys(
        cancel: @escaping @MainActor () -> Void, copyColor: @escaping @MainActor () -> Void
    ) -> Registration? {
        registerTemporarily([
            (KeyCombo(keyCode: UInt32(kVK_Escape), modifiers: 0), cancel),
            (KeyCombo(keyCode: UInt32(kVK_ANSI_C), modifiers: 0), copyColor),
        ])
    }

    /// 临时借用几个键，这样自己的窗口不用抢走按键，前台应用的输入框也就不会失焦。
    /// 要么全部借到，要么一个都不借并返回 nil。用完交给 unregister。
    func registerTemporarily(_ keys: [(KeyCombo, @MainActor () -> Void)]) -> Registration? {
        guard !isSuspended else { return nil }
        var registration = Registration()
        for (combo, action) in keys {
            guard let id = register(combo, action: action) else {
                unregister(registration)
                return nil
            }
            registration.ids[combo] = id
        }
        return registration
    }

    private func register(_ combo: KeyCombo, action: @escaping @MainActor () -> Void) -> UInt32? {
        guard !isRegistered(combo) else { return nil }
        let id = nextID
        nextID += 1
        if combo.isGesture || combo.needsEventTap {
            actions[id] = action
            combos[id] = combo
            if combo.isGesture { updateGestureMonitoring() }
            return id
        }

        installHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode,
            combo.modifiers,
            EventHotKeyID(signature: Self.signature, id: id),
            GetEventDispatcherTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else {
            Log.info("登记快捷键 \(combo.displayString) 失败，系统返回码 \(status)")
            return nil
        }

        refs[id] = ref
        actions[id] = action
        combos[id] = combo
        return id
    }

    /// 让所有已登记的快捷键暂时失效（录制新快捷键时用）。登记记录还留着，resume 时恢复。
    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        sideTap?.update([:])
        for ref in refs.values {
            UnregisterEventHotKey(ref)
        }
        refs.removeAll()
        updateGestureMonitoring()
    }

    /// 恢复 suspend 之前登记的所有快捷键。
    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        for (id, combo) in combos {
            guard !combo.isGesture, !combo.needsEventTap else { continue }
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                combo.keyCode,
                combo.modifiers,
                EventHotKeyID(signature: Self.signature, id: id),
                GetEventDispatcherTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                refs[id] = ref
            }
        }
        updateSideMonitoring()
        updateGestureMonitoring()
    }

    private func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) {
            UnregisterEventHotKey(ref)
        }
        actions.removeValue(forKey: id)
        owners.removeValue(forKey: id)
        if combos.removeValue(forKey: id)?.isGesture == true { updateGestureMonitoring() }
    }

    private func updateGestureMonitoring() {
        let hasActiveGesture = !isSuspended && combos.values.contains(where: \.isGesture)
        if hasActiveGesture {
            ThreeFingerTapMonitor.shared.setHotKeyHandler { [weak self] flags in
                self?.fireThreeFingerTap(flags: flags)
            }
        } else {
            ThreeFingerTapMonitor.shared.setHotKeyHandler(nil)
        }
    }

    private func fireThreeFingerTap(flags: CGEventFlags) {
        if let id = combos.first(where: { $0.value.isGesture && $0.value.matchesModifiers(flags) })?.key {
            fire(id: id)
        }
    }

    func fire(id: UInt32) {
        guard !isSuspended else { return }
        actions[id]?()
    }

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetEventDispatcherTarget(), hotKeyEventHandler, 1, &eventType, nil, nil
        )
        if status != noErr {
            Log.info("安装热键事件处理函数失败，系统返回码 \(status)")
        }
    }
}

/// 系统在热键被按下时调用的函数。系统总是在主线程调用它。
private func hotKeyEventHandler(
    _: EventHandlerCallRef?, _ event: EventRef?, _: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr, hotKeyID.signature == HotKeyCenter.signature else {
        return OSStatus(eventNotHandledErr)
    }

    let id = hotKeyID.id
    MainActor.assumeIsolated {
        HotKeyCenter.shared.fire(id: id)
    }
    return noErr
}
