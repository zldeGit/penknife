import SwiftUI

struct TrackpadGuardView: View {
    @Binding var settings: TrackpadGuardSettings
    let trackpads: [TrackpadDevice]
    let issue: String?
    var count = 0
    var lastResult: TrackpadGuardRules.Outcome?

    var blockedClicks = 0
    @State private var arrivals = 0

    var body: some View {
        Section("触控板防误触") {
            Toggle(isOn: $settings.enabled) {
                Text("保护触控板两个上角")
                Text("手指进入保护区后，暂停移动、点击、拖动和手势，移出保护区后恢复。")
            }
            .toggleStyle(.switch)

            if settings.enabled {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("生效设备（可多选）")
                        Spacer()
                        Text("角落接触 \(count) 次　拦截点击 \(blockedClicks) 次").monospacedDigit()
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    ForEach(trackpads) { device in
                        Toggle(device.name, isOn: selection(for: device.id))
                            .toggleStyle(.checkbox)
                    }
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                    } else if trackpads.isEmpty {
                        hint("未检测到触控板，连接后会自动显示。")
                    } else if settings.selectedIDs.isEmpty {
                        hint("请至少选择一块触控板，防误触才会生效。")
                    } else if !trackpads.contains(where: { settings.selectedIDs.contains($0.id) }) {
                        hint("已选的触控板未连接，防误触暂未生效。")
                    } else if let lastResult {
                        hint(resultText(lastResult))
                    } else {
                        // 没有结果时也占一行。忽隐忽现会让下面的滑块和测试按钮上下跳，指针就点偏了。
                        hint("保护已开启。")
                    }
                }
                Picker("保护模式", selection: $settings.alwaysProtect) {
                    Text("打字时").tag(false)
                    Text("始终").tag(true)
                }
                .pickerStyle(.segmented)
                Picker("区域形状", selection: $settings.shape) {
                    Text("矩形").tag(TrackpadCornerShape.rectangle)
                    Text("扇形").tag(TrackpadCornerShape.sector)
                    Text("三角形").tag(TrackpadCornerShape.triangle)
                }
                .pickerStyle(.segmented)
                HStack(spacing: 16) {
                    preview
                    VStack(spacing: 8) {
                        slider("每侧宽度", $settings.widthPercent, in: 5...45)
                        slider("区域高度", $settings.heightPercent, in: 5...80)
                        if settings.alwaysProtect {
                            hint("手指滑入任一上角也会触发保护，移出或抬手后解除。")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            slider("按键之后", $settings.delayMilliseconds, in: 100...1000, step: 50, unit: String(localized: " 毫秒"))
                        }
                    }
                }
                .padding(.vertical, 4)
                DisclosureGroup("测试防误触") {
                    VStack(alignment: .leading, spacing: 6) {
                        if settings.alwaysProtect {
                            hint("将指针移到按钮上，抬手后用上角轻点。成功拦截时，按钮收到的次数不变。")
                        } else {
                            hint("将指针移到按钮上，抬手后按一下字母键，马上用上角轻点。成功拦截时，按钮收到的次数不变。")
                        }
                        Button {
                            arrivals += 1
                        } label: {
                            Text("测试点击  ·  按钮收到 \(arrivals) 次")
                                .monospacedDigit()
                                .frame(maxWidth: .infinity, minHeight: 30)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                }
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        if !settings.alwaysProtect {
                            hint("手掌先放在角落，按键时也会开始保护。手指一移动就恢复，手掌滑动不会。")
                        }
                        hint("部分系统手势和触控板振动仍可能触发。")
                    }
                    Spacer()
                    Button("还原范围和时长") {
                        let defaults = TrackpadGuardSettings()
                        var updated = settings
                        updated.shape = defaults.shape
                        updated.widthPercent = defaults.widthPercent
                        updated.heightPercent = defaults.heightPercent
                        updated.delayMilliseconds = defaults.delayMilliseconds
                        settings = updated
                    }
                    .help("只恢复范围和保护时长，保留已选设备。")
                }
            }
        }
    }

    private func resultText(_ result: TrackpadGuardRules.Outcome) -> LocalizedStringKey {
        switch result {
        case .protectedContact: "最近一次角落接触已纳入保护。"
        case .blocked: "已拦截最近一次角落操作。"
        case .continuation: "按下后才识别到触点，已拦截后续操作。"
        case .outsideWindow: "接触时未处于打字保护时段，已放行。"
        case .sourceMismatch: "操作来源与所选触控板不符，已放行。"
        case .synthetic: "软件模拟的操作已放行。"
        case .ambiguous: "无法确定是哪块触控板，已放行。"
        case .movedIn: "触点从保护区外滑入，已放行。"
        }
    }

    private func selection(for id: String) -> Binding<Bool> {
        Binding(
            get: { settings.selectedIDs.contains(id) },
            set: { selected in
                if selected {
                    settings.selectedIDs.insert(id)
                } else {
                    settings.selectedIDs.remove(id)
                }
            }
        )
    }

    private func slider(
        _ name: LocalizedStringKey, _ value: Binding<Int>, in range: ClosedRange<Double>,
        step: Double = 1, unit: String = "%"
    ) -> some View {
        let amount = String(value.wrappedValue) + unit
        return HStack(spacing: 8) {
            Text(name).fixedSize().accessibilityHidden(true)
            Slider(value: Binding(
                get: { Double(value.wrappedValue) },
                set: { value.wrappedValue = Int($0.rounded()) }
            ), in: range, step: step) { Text(name) }
                .labelsHidden()
                .accessibilityValue(amount)
            Text(amount)
                .monospacedDigit()
                .frame(width: 68, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private var preview: some View {
        let outline = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return VStack(spacing: 5) {
            Text("靠近键盘的一侧").font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 0) {
                let corner = CornerArea(shape: settings.shape)
                    .fill(Color.accentColor.opacity(0.65))
                    .frame(width: 112 * CGFloat(settings.widthPercent) / 100,
                           height: 80 * CGFloat(settings.heightPercent) / 100)
                corner
                Spacer(minLength: 0)
                corner.scaleEffect(x: -1)
            }
            .frame(width: 112, height: 80, alignment: .top)
            .background(.secondary.opacity(0.08))
            .clipShape(outline)
            .overlay(outline.strokeBorder(.secondary.opacity(0.5)))
        }
        .accessibilityHidden(true)
    }

    private func hint(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }
}

/// 预览里左上角的保护区，右上角左右翻转即可。
private struct CornerArea: Shape {
    let shape: TrackpadCornerShape

    func path(in rect: CGRect) -> Path {
        Path { path in
            switch shape {
            case .rectangle:
                path.addRect(rect)
            case .sector:
                // 宽高不等时，圆弧随之拉伸，和判断触点的算法一致。
                path.move(to: rect.origin)
                path.addArc(center: .zero, radius: 1, startAngle: .zero, endAngle: .degrees(90), clockwise: false,
                            transform: CGAffineTransform(translationX: rect.minX, y: rect.minY)
                                .scaledBy(x: rect.width, y: rect.height))
                path.closeSubpath()
            case .triangle:
                path.move(to: rect.origin)
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.closeSubpath()
            }
        }
    }
}
