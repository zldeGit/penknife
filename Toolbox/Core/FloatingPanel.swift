import AppKit
import SwiftUI

/// 浮在其他应用上面的小窗口，没有标题栏。
/// 它出现和被点击时不会把 Penknife 切成当前应用，用户正在用的应用不受打扰，但它自己能接收按键。
final class FloatingPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isReleasedWhenClosed = false
        // Penknife 平时不是当前应用。不关掉这一项，窗口一出现就会被系统自动藏起来。
        hidesOnDeactivate = false
        // 切换桌面、别的应用全屏时也跟着显示。
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    /// 框选遇到失焦会收起的浮窗时，连点按和拖动也不接管键盘焦点。
    var acceptsKeyFocus = true
    override var canBecomeKey: Bool { acceptsKeyFocus }

    /// 这个窗口正在接收按键时，用户按了 Esc 要做什么。不设就是系统默认行为（什么都不做）。
    var onCancel: (() -> Void)?

    /// 系统规定：按 Esc 时会沿着"谁来处理"的链条找到窗口的这个方法。
    override func cancelOperation(_ sender: Any?) {
        if let onCancel {
            onCancel()
        } else {
            super.cancelOperation(sender)
        }
    }
}

/// 放在悬浮窗里的一块"把手"：按住它拖动，整个窗口跟着走。
/// 悬浮窗没有标题栏，里面的内容又是用另一套界面技术画的，系统自带的"按住背景拖动窗口"对它不起作用，所以单独做一块。
struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        HandleView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class HandleView: NSView {
        /// 窗口不在最前面时，第一下按住也能直接拖。
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

/// 屏幕下方出现一两秒就自动消失的一行提示，例如"已复制到剪贴板"。
@MainActor
enum Toast {
    private static var panel: FloatingPanel?
    private static var hideTask: Task<Void, Never>?

    /// 直接写在代码里的提示，会按系统语言显示。
    static func show(_ text: LocalizedStringResource, seconds: Double = 1.6) {
        show(verbatim: String(localized: text), seconds: seconds)
    }

    /// 已经翻译好的，或者来自系统、服务的文字，原样显示。
    static func show(verbatim text: String, seconds: Double = 1.6) {
        hideTask?.cancel()
        panel?.close()

        let view = NSHostingView(rootView: ToastView(text: text))
        let size = view.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let origin = NSPoint(x: area.midX - size.width / 2, y: area.minY + 120)

        let panel = FloatingPanel(contentRect: NSRect(origin: origin, size: size))
        panel.contentView = view
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.orderFrontRegardless()
        self.panel = panel

        hideTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            panel.close()
        }
    }
}

private struct ToastView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .fixedSize()
    }
}
