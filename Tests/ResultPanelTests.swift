import AppKit
import Carbon.HIToolbox

// swiftc -swift-version 6 Toolbox/Core/AI/*.swift Toolbox/Core/HotKey/*.swift Toolbox/Core/{Log,FloatingPanel,PasteboardContent,PasteboardGuard,SelectedText}.swift Tests/ResultPanelTests.swift -o build/ResultPanelTests && build/ResultPanelTests
// 结果小窗口会不会抢走按键。只用现成的文字，不联网、不碰剪贴板；会临时登记 Esc 和 ⌘回车不到一秒。
@main
@MainActor
struct ResultPanelTests {
    static let escape = KeyCombo(keyCode: UInt32(kVK_Escape), modifiers: 0)
    static let commandReturn = KeyCombo(keyCode: UInt32(kVK_Return), modifiers: UInt32(cmdKey))
    static var center: HotKeyCenter { .shared }

    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        // 能替换原文：不拿按键，点哪里都不拿，借 Esc 和 ⌘回车。
        var replaced: [String] = []
        let panel = make("译文", canReplace: true)
        panel.onReplace = { replaced.append($0) }
        panel.present(takingKeyboard: false)
        settle()
        let window = window(of: panel)
        check(!window.isKeyWindow && !window.canBecomeKey, "能替换时不该拿按键")
        check(window.isVisible, "没显示出来")
        check(center.isRegistered(escape) && center.isRegistered(commandReturn), "没借到 Esc 和 ⌘回车")

        // 钉住后马上还键，取消钉住再借回来。
        clickPin(window)
        check(panel.model.isPinned, "图钉点不动")
        check(!center.isRegistered(escape) && !center.isRegistered(commandReturn), "钉住后没还键")
        clickPin(window)
        check(!panel.model.isPinned && center.isRegistered(escape), "取消钉住后没借回来")
        check(!window.isKeyWindow, "点按钮拿走了按键")

        // ⌘回车：关掉小窗口，把译文交出去，键也还掉。
        press(commandReturn)
        check(replaced == ["译文"], "⌘回车没有替换")
        check(!panel.isOpen && !center.isRegistered(escape) && !center.isRegistered(commandReturn), "替换后没收尾")

        // 不能替换：只借 Esc，不占 ⌘回车。
        let plain = make("回答", canReplace: false)
        plain.present(takingKeyboard: false)
        settle()
        check(center.isRegistered(escape) && !center.isRegistered(commandReturn), "不能替换时不该占 ⌘回车")
        press(escape)
        check(!plain.isOpen && !center.isRegistered(escape), "Esc 没关掉")

        // 没有完整的回答时，⌘回车什么都不做。
        let failed = ResultPanel(title: "测试", near: nil)
        failed.model.answer = AIAnswer(errorMessage: "出错")
        failed.model.canReplace = true
        failed.onReplace = { _ in check(false, "没有回答也替换了") }
        failed.present(takingKeyboard: false)
        press(commandReturn)
        check(failed.isOpen, "没有回答时不该关掉")
        failed.close()

        // Esc 已经被占用：借不到就自己接收按键。
        let taken = center.registerTemporarily([(escape, { @MainActor in })])!
        let fallback = make("回答", canReplace: true)
        fallback.present(takingKeyboard: false)
        check(Self.window(of: fallback).canBecomeKey, "借不到键时应该自己接收按键")
        check(!center.isRegistered(commandReturn), "没借全时不该占着 ⌘回车")
        fallback.close()
        center.unregister(taken)
        print("ResultPanelTests 通过")
    }

    static func make(_ text: String, canReplace: Bool) -> ResultPanel {
        let panel = ResultPanel(title: "测试", near: nil)
        panel.model.answer = AIAnswer(text: text)
        panel.model.canReplace = canReplace
        return panel
    }

    static func window(of panel: ResultPanel) -> NSWindow {
        Mirror(reflecting: panel).children.first { $0.label == "panel" }!.value as! NSWindow
    }

    /// 在进程内触发登记过的键，不向系统发按键。编号从 1 往上加，逐个找到对应的那个。
    static func press(_ combo: KeyCombo) {
        let combos = Mirror(reflecting: center).children
            .first { $0.label == "combos" || $0.label == "_combos" }!.value as! [UInt32: KeyCombo]
        center.fire(id: combos.first { $0.value == combo }!.key)
        settle()
    }

    /// 在进程内点一下图钉：它在右上角，关闭按钮的左边。
    static func clickPin(_ window: NSWindow) {
        let point = NSPoint(x: window.frame.width - 46, y: window.frame.height - 17)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
            )!
        }
        NSApp.postEvent(event(.leftMouseUp), atStart: false)
        window.sendEvent(event(.leftMouseDown))
        settle()
    }

    static func settle() {
        while let event = NSApp.nextEvent(
            matching: .any, until: Date().addingTimeInterval(0.15), inMode: .default, dequeue: true
        ) { NSApp.sendEvent(event) }
    }

    static func check(_ condition: Bool, _ message: String) {
        guard condition else {
            print("失败：\(message)")
            exit(1)
        }
    }
}
