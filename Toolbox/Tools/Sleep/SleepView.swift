import SwiftUI

struct SleepView: View {
    let store: SleepStore

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: store.enabled ? "cup.and.saucer.fill" : "cup.and.saucer")
                    .font(.title2)
                    .foregroundStyle(store.enabled ? Color.accentColor : .secondary)
                    .frame(width: 36, height: 36)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text("防止休眠").font(.title3.weight(.semibold))
                    HStack(spacing: 6) {
                        Circle().fill(indicator).frame(width: 7, height: 7)
                        Text(store.status).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Toggle("接电防休眠", isOn: Binding(get: { store.enabled }, set: { store.setEnabled($0) }))
                    .toggleStyle(.switch)
            }
            .padding(16)
            Divider()
            Form {
                if let warning = store.warning {
                    Section {
                        HStack {
                            Label(warning, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange).font(.callout)
                            Spacer()
                            if store.needsApproval {
                                Button("打开登录项") { store.showLoginItems() }
                            } else {
                                Button("重试") { store.retry() }
                            }
                        }
                    }
                }
                Section {
                    Picker("保持唤醒", selection: bind(\.scope)) {
                        ForEach(SleepPlan.Scope.allCases, id: \.self) { scope in
                            Text(scope.title).tag(scope)
                        }
                    }
                    .pickerStyle(.segmented)
                    if store.plan.scope != .closed {
                        Toggle("开盖时让屏幕常亮", isOn: bind(\.keepScreenOn))
                    }
                    Picker("有效期", selection: bind(\.duration)) {
                        ForEach(SleepPlan.Duration.allCases, id: \.self) { duration in
                            Text(duration.title).tag(duration)
                        }
                    }
                    if store.enabled, let date = store.plan.deadline {
                        LabeledContent("结束时间") {
                            Text(date, format: .dateTime.month().day().hour().minute())
                                .monospacedDigit()
                            Button("重新计时") { store.setEnabled(true) }
                        }
                    }
                } header: {
                    Text("接电时")
                } footer: {
                    Text("\(scopeNote)\(durationNote)")
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    LabeledContent("开关快捷键") {
                        ShortcutRecorderButton(id: "sleep.toggle", combo: store.combo,
                            registration: store.registration, onChange: { store.setShortcut($0) })
                    }
                    if let last = store.report.lastClosure {
                        LabeledContent("上次接电合盖") {
                            Text(last, format: .dateTime.month().day().hour().minute())
                            if store.report.darkConfirmed {
                                Label("内屏已熄灭", systemImage: "checkmark.circle")
                            }
                        }
                    }
                } footer: {
                    Text("退出 Penknife 后规则仍然有效。关闭上方开关可停用后台工具。合盖运行时请保持通风。")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
        }
        .onAppear { store.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.refresh()
        }
    }

    private var indicator: Color {
        if store.warning != nil { return .orange }
        if store.enabled && store.running && store.report.idleHeld { return .green }
        return store.enabled ? .accentColor : .secondary
    }

    private var scopeNote: String {
        switch store.plan.scope {
        case .closed: String(localized: "合盖后内屏熄灭，任务继续运行。开盖时按系统设置休眠。")
        case .both: String(localized: "开盖和合盖都能持续运行，合盖时只熄灭内屏。")
        case .open: String(localized: "开盖时任务持续运行，合盖后按系统设置休眠。")
        }
    }

    private var durationNote: String {
        switch store.plan.duration {
        case .always: String(localized: "拔电后恢复正常睡眠，下次接电自动生效。")
        case .connection: String(localized: "本次拔电后自动关闭，下次需手动开启。")
        default: String(localized: "从开启时计时，到期或拔电即结束。")
        }
    }

    private func bind<T>(_ path: WritableKeyPath<SleepPlan, T>) -> Binding<T> {
        Binding(get: { store.plan[keyPath: path] }, set: { value in store.change { $0[keyPath: path] = value } })
    }
}
