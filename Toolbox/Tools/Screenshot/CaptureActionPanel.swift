import AppKit
import SwiftUI

/// 截完图后用户可以选的几件事。选了之后，"刚截完、等用户决定"这个阶段就结束了。
enum CaptureAction {
    case copy
    case pin
    case save
    /// 把图里的文字识别出来。
    case extractText
    /// 把图发给 AI。
    case askAI
    /// 切到 AI 软件，把图贴进它的输入框。
    case sendToChat(ChatSender.Target)
    case cancel
}

/// 截完图后贴在选区旁边的一条按钮。从右往左按常用程度排：
/// 复制、发到 AI 对话、贴图、保存；提取文字、问 AI；画箭头、画方框、打码、颜色、粗细、撤销；取消。
@MainActor
final class CaptureActionPanel {
    private var panel: FloatingPanel?

    /// - Parameters:
    ///   - preview: 原地显示着刚截下来那张图的窗口。按钮条贴着它放，并且跟着它一起移动。
    ///   - state: 这张图的标注状态，用来高亮正在用的标注工具。
    ///   - targets: 能把图发到哪些 AI 软件，第一个是最近用过的。
    ///   - onSend: 用户选了发到哪个软件；一个能发的都没有时是 nil。按钮条此时还开着，由调用方关掉。
    ///   - onUndo: 撤销上一处标注。
    func show(
        beside preview: NSWindow,
        state: AnnotationState,
        targets: [ChatSender.Target],
        onAction: @escaping (CaptureAction) -> Void,
        onSend: @escaping (ChatSender.Target?) -> Void,
        onUndo: @escaping () -> Void
    ) {
        dismiss()
        let rect = preview.frame

        let view = NSHostingView(rootView: CaptureActionView(
            state: state,
            targets: targets,
            onAction: { [weak self] action in
                self?.dismiss()
                onAction(action)
            },
            onSend: onSend,
            onUndo: onUndo
        ))
        let size = view.fittingSize

        let screen = NSScreen.screens.first { $0.frame.intersects(rect) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? rect
        let gap: CGFloat = 8
        // 优先放在选区正下方、右边对齐；下面没地方就放上面；上下都没地方（选区几乎占满屏幕）就放在选区内的右下角。
        var origin = NSPoint(x: rect.maxX - size.width, y: rect.minY - size.height - gap)
        if origin.y < area.minY {
            origin.y = rect.maxY + gap
        }
        if origin.y + size.height > area.maxY {
            origin.y = rect.minY + gap
        }
        origin.x = min(max(origin.x, area.minX + gap), area.maxX - size.width - gap)

        let panel = FloatingPanel(contentRect: NSRect(origin: origin, size: size))
        panel.contentView = view
        // 比贴图高一层，保证不会被刚截的图盖住。
        panel.level = .statusBar
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        // 挂在图片窗口下面当它的"子窗口"：用户拖动图片时，系统会带着按钮条一起走。
        preview.addChildWindow(panel, ordered: .above)
        self.panel = panel
    }

    func dismiss() {
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.close()
        }
        panel = nil
    }
}

private struct CaptureActionView: View {
    let state: AnnotationState
    let targets: [ChatSender.Target]
    let onAction: (CaptureAction) -> Void
    let onSend: (ChatSender.Target?) -> Void
    let onUndo: () -> Void

    private var styles: AnnotationStyleStore { AnnotationStyleStore.shared }

    /// 排列顺序：越常用的越靠右。
    /// 截图一般是从左上往右下拖，松手时鼠标在选区右下角，而按钮条的右端正好贴着那里，
    /// 所以最常用的"复制"放在最右边，离鼠标最近；最不常用的"取消"放在最左边。
    var body: some View {
        HStack(spacing: 6) {
            Button("取消") { onAction(.cancel) }
                .keyboardShortcut(.cancelAction)
                .help("放弃这张图（Esc）")

            Divider().frame(height: 18)

            Button(action: onUndo) { Image(systemName: "arrow.uturn.backward") }
                .keyboardShortcut("z", modifiers: [])
                .help("撤销上一处标注（Z）")
                .disabled(state.count == 0)
            widthMenu
            colorMenu
            toolButton("mosaic", tool: .mosaic, key: "m", help: "打码：把一块区域变成色块（M），再点一次结束")
            toolButton("rectangle", tool: .rectangle, key: "r", help: "画方框（R），再点一次结束")
            toolButton("arrow.up.right", tool: .arrow, key: "a", help: "画箭头（A），再点一次结束")

            Divider().frame(height: 18)

            button("问 AI", "sparkles", key: "q", help: "把这张图发给 AI（Q）") { onAction(.askAI) }
            button("文字", "text.viewfinder", key: "o", help: "把图里的文字提取出来（O）") { onAction(.extractText) }

            Divider().frame(height: 18)

            button("保存", "square.and.arrow.down", key: "s", help: "保存到 \(ScreenshotStore.saveLocation)（S）") { onAction(.save) }
            button("贴图", "pin", key: "t", help: "留在屏幕上（T）") { onAction(.pin) }
            sendButtons
            button("复制", "doc.on.doc", key: "c", help: "复制到剪贴板（C）") { onAction(.copy) }
        }
        .controlSize(.small)
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .fixedSize()
    }

    /// 发到 AI 对话。按钮上写着会发给谁，发之前就能看到；不对的话从旁边的小箭头里换一个。
    @ViewBuilder private var sendButtons: some View {
        if let target = targets.first {
            button("发到 \(target.name)", "paperplane", key: .return, help: "贴进 \(target.name) 的输入框，不会自动发送（回车）") {
                onSend(target)
            }
        } else {
            button("发到 AI 对话", "paperplane", key: .return, help: "要先打开 Claude、Codex、Orca 或终端（回车）") {
                onSend(nil)
            }
        }
        if targets.count > 1 {
            Menu {
                ForEach(targets.dropFirst()) { target in
                    Button(target.name) { onSend(target) }
                }
            } label: {
                Image(systemName: "chevron.down")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("发到别的软件")
        }
    }

    private func button(
        _ title: LocalizedStringKey, _ symbol: String, key: KeyEquivalent, help: LocalizedStringKey, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
            .keyboardShortcut(key, modifiers: [])
            .help(help)
    }

    /// 标注工具的按钮（只有图标，鼠标停上去有说明）：点一下开始用这个工具，再点一下结束。正在用的那个显示为强调色。
    private func toolButton(
        _ symbol: String, tool: AnnotationTool, key: KeyEquivalent, help: LocalizedStringKey
    ) -> some View {
        Button {
            state.tool = state.tool == tool ? nil : tool
        } label: {
            Image(systemName: symbol)
                .foregroundStyle(state.tool == tool ? Color.accentColor : .primary)
        }
        .keyboardShortcut(key, modifiers: [])
        .help(help)
    }

    /// 选箭头和方框的颜色。选了之后会记住，下次还是这个颜色。
    private var colorMenu: some View {
        Menu {
            ForEach(AnnotationStyleStore.palette.indices, id: \.self) { index in
                Button {
                    styles.setColor(index: index)
                } label: {
                    Label(
                        AnnotationStyleStore.palette[index].name,
                        systemImage: index == styles.colorIndex ? "checkmark" : "circle"
                    )
                }
            }
        } label: {
            Image(systemName: "circle.fill")
                .foregroundStyle(Color(nsColor: styles.color.nsColor))
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("箭头和方框的颜色（现在是\(styles.color.name)）")
    }

    /// 选箭头和方框的粗细。选了之后会记住。
    private var widthMenu: some View {
        Menu {
            ForEach(AnnotationStyleStore.widths.indices, id: \.self) { index in
                Button {
                    styles.setWidth(index: index)
                } label: {
                    Label(
                        AnnotationStyleStore.widths[index].name,
                        systemImage: index == styles.widthIndex ? "checkmark" : "minus"
                    )
                }
            }
        } label: {
            Image(systemName: "lineweight")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("箭头和方框的粗细（现在是\(AnnotationStyleStore.widths[styles.widthIndex].name)）")
    }
}
