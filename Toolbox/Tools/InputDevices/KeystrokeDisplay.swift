import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

/// 把按下的键显示在屏幕下方，录屏、演示时用。
///
/// 关着的时候不监听键盘，也没有窗口；打开时才建，关掉就全部释放。
/// 按键只用来显示，不保存、不写日志。
@MainActor
final class KeystrokeDisplay {
    @Observable
    final class Model {
        var keys: [String] = []
    }

    /// true：普通打字也显示。false：只显示组合键和回车、方向键这类功能键。
    var showsAllKeys = false
    private let model = Model()
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var panel: FloatingPanel?
    private var hideTask: Task<Void, Never>?

    /// 最多同时显示几个键。
    private static let maxKeys = 8
    private static let panelSize = NSSize(width: 900, height: 80)

    /// 开始。没有辅助功能授权时系统不让监听，返回 false。
    func start() -> Bool {
        guard port == nil else { return true }
        // "只听"的监听：按键照常送到各个应用，这里只是旁观。
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(1) << CGEventType.keyDown.rawValue,
            callback: keystrokeCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.port = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    func stop() {
        hideTask?.cancel()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
        source = nil
        port = nil
        hide()
    }

    fileprivate func handle(_ type: CGEventType, keyCode: UInt32, flags: CGEventFlags) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return
        }
        guard type == .keyDown,
              let text = Self.text(keyCode: keyCode, flags: flags, showsAllKeys: showsAllKeys)
        else { return }
        model.keys = Array((model.keys + [text]).suffix(Self.maxKeys))
        showPanel()
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    /// 这次按键显示成什么；不该显示时返回 nil。
    static func text(keyCode: UInt32, flags: CGEventFlags, showsAllKeys: Bool) -> String? {
        var modifiers = 0
        if flags.contains(.maskCommand) { modifiers |= cmdKey }
        if flags.contains(.maskAlternate) { modifiers |= optionKey }
        if flags.contains(.maskControl) { modifiers |= controlKey }
        if flags.contains(.maskShift) { modifiers |= shiftKey }
        let isCombination = modifiers & (cmdKey | optionKey | controlKey) != 0
        guard showsAllKeys || isCombination || specialKeys.contains(Int(keyCode)) else { return nil }
        return KeyCombo(keyCode: keyCode, modifiers: UInt32(modifiers)).displayString
    }

    private static let specialKeys: Set<Int> = [
        kVK_Return, kVK_Tab, kVK_Escape, kVK_Delete, kVK_ForwardDelete,
        kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
        kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown,
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
        kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
    ]

    private func showPanel() {
        guard panel == nil else { return }
        // 显示在鼠标所在的那块屏幕，下方居中。
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? .zero
        let size = Self.panelSize
        let panel = FloatingPanel(contentRect: NSRect(
            x: area.midX - size.width / 2, y: area.minY + 60, width: size.width, height: size.height
        ))
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.contentView = NSHostingView(rootView: KeystrokeView(model: model))
        panel.orderFrontRegardless()
        self.panel = panel
    }

    private func hide() {
        panel?.close()
        panel = nil
        model.keys = []
    }
}

private func keystrokeCallback(
    _: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ info: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let info {
        let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        // 监听挂在主线程上，回调也在主线程。
        nonisolated(unsafe) let pointer = info
        MainActor.assumeIsolated {
            Unmanaged<KeystrokeDisplay>.fromOpaque(pointer).takeUnretainedValue()
                .handle(type, keyCode: keyCode, flags: flags)
        }
    }
    return Unmanaged.passUnretained(event)
}

private struct KeystrokeView: View {
    let model: KeystrokeDisplay.Model

    var body: some View {
        HStack(spacing: 8) {
            ForEach(model.keys.indices, id: \.self) { index in
                Text(model.keys[index])
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .fixedSize()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
