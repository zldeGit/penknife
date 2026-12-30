import AppKit
import Observation
import SwiftUI

/// 显示一段结果的小窗口：AI 的回答、译文、从图里提取出来的文字都用它。
/// 它浮在其他应用上面，可以拖动、可以同时开好几个，关掉之前一直留在屏幕上。
@MainActor
final class ResultPanel {
    @Observable
    final class Model {
        var title: String
        var text = ""
        var isLoading = false
        var errorMessage: String?
        /// 回答之外要顺带告诉用户的一句话（例如"这个模型不接受思考等级设置"）。
        var note: String?
        /// 是否显示"替换原文"按钮。
        var canReplace = false

        init(title: String) {
            self.title = title
        }
    }

    let model: Model
    /// 用户点了"替换原文"。小窗口此时已经关掉，参数是要写回去的文字。
    var onReplace: ((String) -> Void)?
    /// 正在等 AI 回答的那个任务；窗口关掉时一并取消。
    var task: Task<Void, Never>?

    private let panel: FloatingPanel
    /// 开着的小窗口都记在这里，否则没人持有它们，会被系统回收。
    private static var open: [ResultPanel] = []

    private static let size = NSSize(width: 400, height: 280)

    /// - Parameter anchor: 小窗口贴着它放（屏幕坐标）。传 nil 就放在鼠标旁边。
    init(title: String, near anchor: NSRect?) {
        model = Model(title: title)
        panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: Self.size))
        panel.contentView = NSHostingView(rootView: ResultPanelView(
            model: model,
            onCopy: { [weak self] in self?.copy() },
            onReplace: { [weak self] in self?.replace() },
            onClose: { [weak self] in self?.close() }
        ))
        panel.setFrame(NSRect(origin: Self.origin(near: anchor), size: Self.size), display: true)
        panel.onCancel = { [weak self] in self?.close() }
        // 让它接收按键，这样一出现就能按 Esc 关掉，也能直接选中里面的文字。
        // 它不会把 Penknife 切成当前应用；关掉之后，按键回到用户原来的应用，所以"替换原文"仍然能贴回原处。
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        Self.open.append(self)
    }

    func close() {
        task?.cancel()
        panel.close()
        Self.open.removeAll { $0 === self }
    }

    private func copy() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(model.text, forType: .string)
        Toast.show("已复制")
    }

    private func replace() {
        let text = model.text
        let handler = onReplace
        // 先关掉自己，把按键还给原来的应用，再去写回。
        close()
        handler?(text)
    }

    /// 优先放在 anchor 右边，放不下放左边，再放不下放下面；最后保证不超出屏幕。
    private static func origin(near anchor: NSRect?) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let anchor = anchor ?? NSRect(x: mouse.x, y: mouse.y, width: 1, height: 1)
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(origin: .zero, size: size)
        let gap: CGFloat = 10

        var origin = NSPoint(x: anchor.maxX + gap, y: anchor.maxY - size.height)
        if origin.x + size.width > area.maxX {
            origin.x = anchor.minX - gap - size.width
        }
        if origin.x < area.minX {
            origin = NSPoint(x: anchor.minX, y: anchor.minY - gap - size.height)
        }
        origin.x = min(max(origin.x, area.minX + gap), area.maxX - size.width - gap)
        origin.y = min(max(origin.y, area.minY + gap), area.maxY - size.height - gap)
        return origin
    }
}

private struct ResultPanelView: View {
    let model: ResultPanel.Model
    let onCopy: () -> Void
    let onReplace: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                // 标题这一栏是拖动窗口的"把手"：按住它可以把窗口拖到别处。
                HStack {
                    Text(model.title).font(.headline)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .overlay(WindowDragHandle())
                .help("按住这里可以拖动窗口")
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
                .help("关闭（Esc）")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if let note = model.note, !model.isLoading {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }

            if model.errorMessage == nil, !model.text.isEmpty {
                Divider()
                HStack(spacing: 8) {
                    Button("复制", systemImage: "doc.on.doc", action: onCopy)
                    if model.canReplace {
                        Button("替换原文", systemImage: "arrow.uturn.left", action: onReplace)
                            .keyboardShortcut(.return, modifiers: .command)
                            .help("用回答换掉选中的文字（⌘回车）")
                        Text(verbatim: "⌘↩").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.isLoading {
                        ProgressView().controlSize(.small)
                        Text("正在生成…").font(.callout).foregroundStyle(.secondary)
                    }
                }
                // 没生成完时不能复制和替换，免得只拿到半句话。
                .disabled(model.isLoading)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private var content: some View {
        if model.isLoading, model.text.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在等 AI 回答…").foregroundStyle(.secondary)
            }
            .padding(12)
        } else if let errorMessage = model.errorMessage {
            ScrollView {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        } else {
            ScrollView {
                Text(model.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
    }
}

/// 调用 AI 并把回答显示在小窗口里。各个工具要用 AI 时都走这里。
@MainActor
enum AIRunner {
    /// - Parameters:
    ///   - title: 小窗口的标题，一般是指令的名字。
    ///   - anchor: 小窗口贴着它放（屏幕坐标）；传 nil 放在鼠标旁边。
    ///   - allowReplace: 回答出来后是否提供"替换原文"按钮（只在处理选中的文字时有意义）。
    @discardableResult
    static func run(
        title: String, request: AIRequest, near anchor: NSRect?, allowReplace: Bool = false
    ) -> ResultPanel {
        let panel = ResultPanel(title: title, near: anchor)
        let settings = AISettings.shared
        guard settings.isConfigured, let apiKey = settings.apiKey() else {
            panel.model.errorMessage = AIError.notConfigured.localizedDescription
            return panel
        }

        if allowReplace {
            panel.model.canReplace = true
            panel.onReplace = { text in
                Task {
                    // 等小窗口彻底关掉、原来的应用重新接收按键。
                    try? await Task.sleep(for: .milliseconds(150))
                    await SelectedText.replace(with: text)
                }
            }
        }

        let baseURL = settings.baseURL
        let model = settings.model
        let reasoningEffort = settings.reasoningEffort
        panel.model.isLoading = true
        panel.task = Task {
            do {
                let response = try await AIClient.complete(
                    request, baseURL: baseURL, model: model, apiKey: apiKey,
                    reasoningEffort: reasoningEffort,
                    onPartial: { panel.model.text = $0 }
                )
                panel.model.text = response.text
                panel.model.note = response.note
            } catch is CancellationError {
                // 用户关掉了小窗口，不用提示。
            } catch {
                if panel.model.text.isEmpty {
                    panel.model.errorMessage = error.localizedDescription
                } else {
                    // 已经显示了一部分：留着给用户看，但不让拿它去替换原文。
                    panel.model.canReplace = false
                    panel.model.note = String(localized: "回答没有生成完就断了：\(error.localizedDescription)")
                }
            }
            panel.model.isLoading = false
        }
        return panel
    }

    /// 不调用 AI，直接显示一段现成的文字（例如从图里提取出来的字）。
    @discardableResult
    static func showText(title: String, text: String, near anchor: NSRect?) -> ResultPanel {
        let panel = ResultPanel(title: title, near: anchor)
        panel.model.text = text
        return panel
    }
}
