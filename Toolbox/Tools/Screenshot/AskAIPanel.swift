import AppKit
import SwiftUI

/// "问 AI"的小面板：先让用户看到将要发出去的是哪张图，再选一条现成的指令，或者自己写一句问题。
/// 只有用户在这里点了某条指令或"发送"，图才会发出去。
@MainActor
final class AskAIPanel {
    private var panel: FloatingPanel?

    /// - Parameters:
    ///   - anchor: 面板贴着它放（屏幕坐标），一般是截图所在的位置。
    ///   - onSubmit: 用户做了选择。两个参数是结果小窗口的标题、交给 AI 的要求。
    func show(
        image: NSImage, pixelSize: CGSize, near anchor: NSRect,
        onSubmit: @escaping (_ title: String, _ prompt: String) -> Void
    ) {
        dismiss()
        let view = NSHostingView(rootView: AskAIView(
            image: image,
            pixelSize: pixelSize,
            commands: AISettings.shared.commands,
            isConfigured: AISettings.shared.isConfigured,
            onSubmit: { [weak self] title, prompt in
                self?.dismiss()
                onSubmit(title, prompt)
            },
            onCancel: { [weak self] in self?.dismiss() }
        ))
        let size = view.fittingSize

        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let area = screen?.visibleFrame ?? anchor
        let gap: CGFloat = 10
        // 优先放在图的右边，放不下放左边，再不行就叠在图上。
        var origin = NSPoint(x: anchor.maxX + gap, y: anchor.maxY - size.height)
        if origin.x + size.width > area.maxX {
            origin.x = anchor.minX - gap - size.width
        }
        origin.x = min(max(origin.x, area.minX + gap), area.maxX - size.width - gap)
        origin.y = min(max(origin.y, area.minY + gap), area.maxY - size.height - gap)

        let panel = FloatingPanel(contentRect: NSRect(origin: origin, size: size))
        panel.contentView = view
        panel.level = .statusBar
        // 要在里面打字，所以让它接收按键。
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func dismiss() {
        panel?.close()
        panel = nil
    }
}

private struct AskAIView: View {
    let image: NSImage
    let pixelSize: CGSize
    let commands: [AICommand]
    let isConfigured: Bool
    let onSubmit: (String, String) -> Void
    let onCancel: () -> Void

    @State private var question = ""
    @FocusState private var questionFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(nsImage: image)
                    .resizable()
                    .frame(width: thumbnailSize.width, height: thumbnailSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.separator))
                VStack(alignment: .leading, spacing: 4) {
                    Text("这张图会发给 AI").font(.headline)
                    Text("\(Int(pixelSize.width)) × \(Int(pixelSize.height)) 像素。发送前会缩到长边不超过 1600 像素。图上的标注会一起发出去。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !isConfigured {
                Label("还没有配置 AI 接口，请先到 Penknife 的“AI 助手”页填写。", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            // 现成的指令，一行排不下就换行。
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows.indices, id: \.self) { index in
                    HStack(spacing: 6) {
                        ForEach(rows[index]) { command in
                            Button(command.name) { onSubmit(command.name, command.prompt) }
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                TextField("或者直接写一句问题，回车发送", text: $question)
                    .textFieldStyle(.roundedBorder)
                    .focused($questionFocused)
                    .onSubmit(send)
                Button("发送", action: send)
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            HStack {
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(12)
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .onAppear { questionFocused = true }
    }

    private func send() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onSubmit(String(localized: "问 AI"), text)
    }

    /// 每行最多放 4 条指令。
    private var rows: [[AICommand]] {
        stride(from: 0, to: commands.count, by: 4).map {
            Array(commands[$0..<min($0 + 4, commands.count)])
        }
    }

    /// 缩略图最大 110×80，小图不放大。
    private var thumbnailSize: CGSize {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return CGSize(width: 1, height: 1) }
        let scale = min(1, 110 / size.width, 80 / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}
