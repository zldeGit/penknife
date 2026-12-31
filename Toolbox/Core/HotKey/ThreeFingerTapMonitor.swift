import AppKit
import CoreGraphics
import Darwin
import Foundation
import IOKit
import os

/// 纯状态机：判断一串触控板接触帧是否构成一次干净的「三指轻点」。
///
/// 刻意不引入系统拦截，完全靠位移、时长、指尖数量与物理按压状态过滤掉：
/// - 三指左右/上下切换窗口或桌面
/// - 四指及以上手势（含抬起过程中短暂经过三指）
/// - 单指/双指操作后补第三指的误触
/// - 物理按压触控板
struct ThreeFingerTapRecognizer: Sendable {
    struct Contact: Sendable, Equatable {
        var identifier: Int32
        var state: Int32
        var x: Float
        var y: Float
        /// 接触面长轴，单位毫米。0 表示没有这项数据。
        var size: Float = 0
    }

    /// 首指落触到全部抬起的总时长上限（秒）。
    static let maxTapDuration: Double = 0.35
    /// 首指落触到同时达到三指的间隔上限（秒）。
    static let maxThreeFingerArrivalDelay: Double = 0.15
    /// 任一手指相对落点的归一化欧氏位移上限。
    static let maxFingerTravel: Float = 0.05
    /// 三指质心相对三指刚落齐时的归一化位移上限（拦截三指轻扫切换窗口/桌面）。
    static let maxCentroidTravel: Float = 0.035
    /// 两次触发之间的最小冷却间隔（秒）。
    static let cooldown: Double = 0.20
    /// 两帧间隔超过该值或时间戳回退时，视为异常残留会话并重置。
    static let staleSessionGap: Double = 1.0

    private var inSession = false
    private var sessionStartTime: Double = 0
    private var lastFrameTime: Double = 0
    private var threeFingerReachedTime: Double?
    private var initialPositions: [Int32: (Float, Float)] = [:]
    private var initialCentroid: (Float, Float)?
    private var distinctFingerIDs: Set<Int32> = []
    private var peakFingerCount = 0
    private var modifiersAtThreeFingers: CGEventFlags = []
    private var invalidated = false
    private var lastTriggeredTime: Double = -.infinity

    mutating func reset() {
        inSession = false
        sessionStartTime = 0
        lastFrameTime = 0
        threeFingerReachedTime = nil
        initialPositions.removeAll(keepingCapacity: true)
        initialCentroid = nil
        distinctFingerIDs.removeAll(keepingCapacity: true)
        peakFingerCount = 0
        modifiersAtThreeFingers = []
        invalidated = false
    }

    /// 按三指到齐时的修饰键和左右位置判断，之后松开修饰键不影响本次手势。
    mutating func processFrame(
        contacts: [Contact],
        timestamp: Double,
        physicalButtonDown: Bool,
        currentModifiers: @autoclosure () -> CGEventFlags
    ) -> CGEventFlags? {
        // 只将 makeTouch(3) / touching(4) 视为有效接触，忽略悬停和离场态。
        let active = contacts.filter { $0.state == 3 || $0.state == 4 }

        if inSession, (timestamp < lastFrameTime || (timestamp - lastFrameTime) > Self.staleSessionGap) {
            reset()
        }

        guard !active.isEmpty else {
            guard inSession else { return nil }
            let duration = timestamp - sessionStartTime
            let shouldTrigger: Bool
            if !invalidated,
               peakFingerCount == 3,
               distinctFingerIDs.count == 3,
               let reached = threeFingerReachedTime,
               (reached - sessionStartTime) <= Self.maxThreeFingerArrivalDelay,
               duration >= 0,
               duration <= Self.maxTapDuration,
               (timestamp - lastTriggeredTime) >= Self.cooldown {
                shouldTrigger = true
            } else {
                shouldTrigger = false
            }
            let result = shouldTrigger ? modifiersAtThreeFingers : nil
            if shouldTrigger {
                lastTriggeredTime = timestamp
            }
            reset()
            return result
        }

        if !inSession {
            inSession = true
            sessionStartTime = timestamp
            invalidated = false
        }
        lastFrameTime = timestamp

        if physicalButtonDown || (timestamp - sessionStartTime) > Self.maxTapDuration {
            invalidated = true
        }

        let maxFingerTravelSq = Self.maxFingerTravel * Self.maxFingerTravel
        for contact in active {
            distinctFingerIDs.insert(contact.identifier)
            if let start = initialPositions[contact.identifier] {
                let dx = contact.x - start.0
                let dy = contact.y - start.1
                if (dx * dx + dy * dy) > maxFingerTravelSq {
                    invalidated = true
                }
            } else {
                initialPositions[contact.identifier] = (contact.x, contact.y)
            }
        }

        if active.count > peakFingerCount {
            peakFingerCount = active.count
        }
        if active.count > 3 || distinctFingerIDs.count > 3 {
            invalidated = true
        }

        if active.count == 3 {
            let cx = active.reduce(Float(0)) { $0 + $1.x } / 3
            let cy = active.reduce(Float(0)) { $0 + $1.y } / 3
            if threeFingerReachedTime == nil {
                threeFingerReachedTime = timestamp
                initialCentroid = (cx, cy)
                modifiersAtThreeFingers = currentModifiers()
                if (timestamp - sessionStartTime) > Self.maxThreeFingerArrivalDelay {
                    invalidated = true
                }
            } else if let start = initialCentroid {
                let dx = cx - start.0
                let dy = cy - start.1
                if (dx * dx + dy * dy) > (Self.maxCentroidTravel * Self.maxCentroidTravel) {
                    invalidated = true
                }
            }
        }

        return nil
    }
}

// MARK: - MultitouchSupport 动态加载与回调桥

private typealias MTContactCallback = @convention(c) (
    UnsafeMutableRawPointer, UnsafeMutableRawPointer?, Int32, Double, Int32
) -> Int32

private struct MultitouchAPI: @unchecked Sendable {
    typealias CreateListFn = @convention(c) () -> UnsafeMutableRawPointer?
    typealias RegisterCallbackFn = @convention(c) (UnsafeMutableRawPointer, MTContactCallback) -> Void
    typealias UnregisterCallbackFn = @convention(c) (UnsafeMutableRawPointer, MTContactCallback) -> Void
    typealias StartFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
    typealias StopFn = @convention(c) (UnsafeMutableRawPointer) -> Void
    typealias GetDeviceIDFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt64>) -> Int32
    typealias IsRunningFn = @convention(c) (UnsafeMutableRawPointer) -> UInt8

    let createList: CreateListFn
    let registerCallback: RegisterCallbackFn
    let unregisterCallback: UnregisterCallbackFn
    let start: StartFn
    let stop: StopFn
    let getDeviceID: GetDeviceIDFn
    let isRunning: IsRunningFn

    static func load() -> MultitouchAPI? {
        let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let handle = dlopen(path, RTLD_LAZY) else {
            Log.info("无法加载 MultitouchSupport.framework")
            return nil
        }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let ptr = dlsym(handle, name) else {
                Log.info("MultitouchSupport 缺少符号：\(name)")
                return nil
            }
            return unsafeBitCast(ptr, to: type)
        }
        guard let createList = symbol("MTDeviceCreateList", as: CreateListFn.self),
              let registerCallback = symbol("MTRegisterContactFrameCallback", as: RegisterCallbackFn.self),
              let unregisterCallback = symbol("MTUnregisterContactFrameCallback", as: UnregisterCallbackFn.self),
              let start = symbol("MTDeviceStart", as: StartFn.self),
              let stop = symbol("MTDeviceStop", as: StopFn.self),
              let getDeviceID = symbol("MTDeviceGetDeviceID", as: GetDeviceIDFn.self),
              let isRunning = symbol("MTDeviceIsRunning", as: IsRunningFn.self)
        else { return nil }

        return MultitouchAPI(
            createList: createList,
            registerCallback: registerCallback,
            unregisterCallback: unregisterCallback,
            start: start,
            stop: stop,
            getDeviceID: getDeviceID,
            isRunning: isRunning
        )
    }
}

/// 一个设备只启动一次。额外的帧订阅者与快捷键共用同一批触点、热插拔和睡眠恢复。
struct TrackpadFrameObserver: Sendable {
    /// true 表示这段接触已屏蔽，不能触发快捷键或录入三指手势。
    let receive: @Sendable (UInt64, [ThreeFingerTapRecognizer.Contact]) -> Bool
    let devicesChanged: @MainActor @Sendable (Set<UInt64>?) -> Void
    var reset: @Sendable () -> Void = {}
}

private struct ContactState: Sendable {
    struct Entry: Sendable {
        let id: UInt64
        var recognizer = ThreeFingerTapRecognizer()
    }
    var devices: [UInt: Entry] = [:]
    var observer: TrackpadFrameObserver?
    var recognizeTaps = false
}
private let contactState = OSAllocatedUnfairLock(initialState: ContactState())

/// LP64 下 MTTouch 结构体布局常量。
private enum MTTouchLayout {
    static let stride = 96
    static let identifierOffset = 16
    static let stateOffset = 20
    static let normalizedXOffset = 32
    static let normalizedYOffset = 36
    static let majorAxisOffset = 60
}

private func threeFingerContactCallback(
    device: UnsafeMutableRawPointer,
    touchesPtr: UnsafeMutableRawPointer?,
    count: Int32,
    timestamp: Double,
    _: Int32
) -> Int32 {
    let contactCount = max(0, Int(count))
    var contacts: [ThreeFingerTapRecognizer.Contact] = []
    if let touchesPtr, contactCount > 0 {
        contacts.reserveCapacity(contactCount)
        for index in 0..<contactCount {
            let base = touchesPtr.advanced(by: index * MTTouchLayout.stride)
            let identifier = base.loadUnaligned(fromByteOffset: MTTouchLayout.identifierOffset, as: Int32.self)
            let state = base.loadUnaligned(fromByteOffset: MTTouchLayout.stateOffset, as: Int32.self)
            let x = base.loadUnaligned(fromByteOffset: MTTouchLayout.normalizedXOffset, as: Float.self)
            let y = base.loadUnaligned(fromByteOffset: MTTouchLayout.normalizedYOffset, as: Float.self)
            let size = base.loadUnaligned(fromByteOffset: MTTouchLayout.majorAxisOffset, as: Float.self)
            contacts.append(.init(identifier: identifier, state: state, x: x, y: y, size: size))
        }
    }

    let key = UInt(bitPattern: device)
    let (id, observer, recognizeTaps) = contactState.withLock {
        ($0.devices[key]?.id, $0.observer, $0.recognizeTaps)
    }
    guard let id else { return 0 }
    if observer?.receive(id, contacts) == true {
        if recognizeTaps {
            contactState.withLock { $0.devices[key]?.recognizer.reset() }
        }
        return 0
    }
    guard recognizeTaps else { return 0 }
    let physicalButtonDown = CGEventSource.buttonState(.hidSystemState, button: .left)
        || CGEventSource.buttonState(.hidSystemState, button: .right)
    let snapshot = contacts
    let triggeredModifiers = contactState.withLock { state -> CGEventFlags? in
        guard state.recognizeTaps, state.devices[key]?.id == id else { return nil }
        return state.devices[key]?.recognizer.processFrame(
            contacts: snapshot,
            timestamp: timestamp,
            physicalButtonDown: physicalButtonDown,
            currentModifiers: ShortcutModifier.gestureFlags(CGEventSource.flagsState(.hidSystemState)) {
                CGEventSource.keyState(.hidSystemState, key: $0)
            }
        )
    }

    if let triggeredModifiers {
        Task { @MainActor in
            ThreeFingerTapMonitor.shared.deliverTap(modifiers: triggeredModifiers)
        }
    }
    return 0
}

// MARK: - 触控板监听管理器

/// 只读旁听内置触控板与外接妙控板，识别三指轻点事件。
/// 录制、三指轻点快捷键和触控板防误触都不需要触点时，释放设备。
@MainActor
final class ThreeFingerTapMonitor {
    static let shared = ThreeFingerTapMonitor()

    private var hotKeyHandler: (@MainActor (CGEventFlags) -> Void)?
    private var recorderHandler: (@MainActor (UInt32) -> Void)?
    private var frameObserver: TrackpadFrameObserver?

    private var api: MultitouchAPI?
    private var apiLoadAttempted = false
    private var isRunning = false
    /// 以设备硬件 ID（无 ID 时退化为指针值）为键，持有强引用直到卸载。
    private var activeDevices: [UInt64: AnyObject] = [:]

    private var notifyPort: IONotificationPortRef?
    private var matchedIterator: io_iterator_t = 0
    private var terminatedIterator: io_iterator_t = 0
    private var wakeObserver: NSObjectProtocol?
    private var pendingSync: Task<Void, Never>?

    private init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    func setHotKeyHandler(_ handler: (@MainActor (CGEventFlags) -> Void)?) {
        hotKeyHandler = handler
        updateRunningState()
    }

    func setRecorderHandler(_ handler: (@MainActor (UInt32) -> Void)?) {
        recorderHandler = handler
        updateRunningState()
    }

    func setFrameObserver(_ observer: TrackpadFrameObserver?) {
        let wasRunning = isRunning
        frameObserver = observer
        contactState.withLock { $0.observer = observer }
        updateRunningState()
        // 冷启动成功时 syncDevices 已通知。复用现有连接或加载失败时也要提供状态。
        if wasRunning || !isRunning {
            observer?.devicesChanged(isRunning ? Set(activeDevices.keys) : nil)
        }
    }

    fileprivate func deliverTap(modifiers: CGEventFlags) {
        if let recorderHandler {
            recorderHandler(KeyCombo.carbonModifiers(from: modifiers))
        } else if let hotKeyHandler {
            hotKeyHandler(modifiers)
        }
    }

    private func updateRunningState() {
        let recognize = hotKeyHandler != nil || recorderHandler != nil
        contactState.withLock { state in
            if state.recognizeTaps != recognize {
                state.recognizeTaps = recognize
                for key in state.devices.keys { state.devices[key]?.recognizer.reset() }
            }
        }
        if recognize || frameObserver != nil {
            start()
        } else {
            stop()
        }
    }

    private func start() {
        guard !isRunning else { return }
        if !apiLoadAttempted {
            apiLoadAttempted = true
            api = MultitouchAPI.load()
        }
        guard api != nil else { return }

        isRunning = true
        startObserving()
        syncDevices()
    }

    private func stop() {
        guard isRunning || !activeDevices.isEmpty else { return }
        isRunning = false
        pendingSync?.cancel()
        pendingSync = nil
        stopObserving()
        detachAllDevices()
    }

    // MARK: - 设备同步

    private func syncDevices() {
        guard isRunning, let api else { return }

        let previousCount = activeDevices.count
        var listed: [UInt64: AnyObject] = [:]
        if let rawList = api.createList() {
            let array = Unmanaged<CFArray>.fromOpaque(rawList).takeRetainedValue()
            let count = CFArrayGetCount(array)
            for index in 0..<count {
                guard let item = CFArrayGetValueAtIndex(array, index) else { continue }
                let device = Unmanaged<AnyObject>.fromOpaque(item).takeUnretainedValue()
                let id = deviceKey(for: device, api: api)
                listed[id] = device
            }
        }

        // 先移除已经断开或不再运行的设备。
        let staleKeys = activeDevices.keys.filter { key in
            guard let existing = activeDevices[key] else { return true }
            let raw = Unmanaged.passUnretained(existing).toOpaque()
            return listed[key] == nil || api.isRunning(raw) == 0
        }
        for key in staleKeys {
            if let device = activeDevices.removeValue(forKey: key) {
                detach(device, api: api)
            }
        }

        // 再挂上新出现的设备。
        for (key, device) in listed where activeDevices[key] == nil {
            let raw = Unmanaged.passUnretained(device).toOpaque()
            let pointerKey = UInt(bitPattern: raw)
            contactState.withLock { $0.devices[pointerKey] = .init(id: key) }
            api.registerCallback(raw, threeFingerContactCallback)
            if api.start(raw, 0) == 0 {
                activeDevices[key] = device
            } else {
                api.unregisterCallback(raw, threeFingerContactCallback)
                _ = contactState.withLock { $0.devices.removeValue(forKey: pointerKey) }
                Log.info("启动触控板监听失败")
            }
        }

        if activeDevices.count != previousCount {
            Log.info("触控板监听：当前已连接 \(activeDevices.count) 个设备")
        }
        frameObserver?.devicesChanged(Set(activeDevices.keys))
    }

    private func detachAllDevices() {
        guard let api else {
            activeDevices.removeAll()
            contactState.withLock { $0.devices.removeAll() }
            return
        }
        let devices = Array(activeDevices.values)
        activeDevices.removeAll()
        for device in devices {
            detach(device, api: api)
        }
        contactState.withLock { $0.devices.removeAll() }
    }

    private func detach(_ device: AnyObject, api: MultitouchAPI) {
        let raw = Unmanaged.passUnretained(device).toOpaque()
        api.unregisterCallback(raw, threeFingerContactCallback)
        api.stop(raw)
        let pointerKey = UInt(bitPattern: raw)
        _ = contactState.withLock { $0.devices.removeValue(forKey: pointerKey) }
    }

    private func deviceKey(for device: AnyObject, api: MultitouchAPI) -> UInt64 {
        let raw = Unmanaged.passUnretained(device).toOpaque()
        var deviceID: UInt64 = 0
        if api.getDeviceID(raw, &deviceID) == 0, deviceID != 0 {
            return deviceID
        }
        return UInt64(UInt(bitPattern: raw))
    }

    // MARK: - 热插拔与唤醒监听

    private func startObserving() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    contactState.withLock { state in
                        for key in state.devices.keys {
                            state.devices[key]?.recognizer.reset()
                        }
                    }
                    self?.frameObserver?.reset()
                    self?.scheduleSync(after: .milliseconds(1000))
                }
            }
        }

        guard notifyPort == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, .main)
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()

        // 每次调用 IOServiceMatching 必须独立创建字典，不能复用。
        IOServiceAddMatchingNotification(
            port, kIOFirstMatchNotification, IOServiceMatching("AppleMultitouchDevice"),
            trackpadDevicesChanged, selfPointer, &matchedIterator
        )
        drain(matchedIterator)

        IOServiceAddMatchingNotification(
            port, kIOTerminatedNotification, IOServiceMatching("AppleMultitouchDevice"),
            trackpadDevicesChanged, selfPointer, &terminatedIterator
        )
        drain(terminatedIterator)
    }

    private func stopObserving() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        if matchedIterator != 0 {
            IOObjectRelease(matchedIterator)
            matchedIterator = 0
        }
        if terminatedIterator != 0 {
            IOObjectRelease(terminatedIterator)
            terminatedIterator = 0
        }
        if let notifyPort {
            IONotificationPortDestroy(notifyPort)
            self.notifyPort = nil
        }
    }

    fileprivate func drain(_ iterator: io_iterator_t) {
        while case let object = IOIteratorNext(iterator), object != 0 {
            IOObjectRelease(object)
        }
    }

    fileprivate func scheduleSync(after delay: Duration = .milliseconds(500)) {
        pendingSync?.cancel()
        pendingSync = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.syncDevices()
        }
    }
}

private func trackpadDevicesChanged(_ info: UnsafeMutableRawPointer?, _ iterator: io_iterator_t) {
    guard let info else { return }
    nonisolated(unsafe) let pointer = info
    MainActor.assumeIsolated {
        let monitor = Unmanaged<ThreeFingerTapMonitor>.fromOpaque(pointer).takeUnretainedValue()
        monitor.drain(iterator)
        monitor.scheduleSync()
    }
}
