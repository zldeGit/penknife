import Foundation

// swiftc -swift-version 6 Toolbox/Core/HotKey/{KeyCombo,ThreeFingerTapMonitor}.swift Toolbox/Core/Log.swift Toolbox/Tools/InputDevices/{TrackpadDevice,TrackpadGuardRules}.swift Tests/TrackpadGuardTests.swift -o build/TrackpadGuardTests && build/TrackpadGuardTests
// 仅模拟触点、按键间隔和点击，不接入设备，也不向系统投递事件。
@main
struct TrackpadGuardTests {
    typealias Contact = ThreeFingerTapRecognizer.Contact
    static let builtIn = TrackpadDevice(id: "built-in", name: "内建触控板", touchID: 1, senderIDs: [10])
    static let pad = TrackpadDevice(id: "serial/A", name: "妙控板", touchID: 2, senderIDs: [20, 21])
    static let enabled = TrackpadGuardSettings(enabled: true, selectedIDs: [pad.id])
    static let left = Contact(identifier: 1, state: 3, x: 0.1, y: 0.9)
    static let right = Contact(identifier: 2, state: 4, x: 0.9, y: 0.9)
    static let center = Contact(identifier: 1, state: 4, x: 0.5, y: 0.5)

    static func main() throws {
        try settingsAndBounds()
        try cornerShapes()
        devicesAndTiming()
        contactSequences()
        releaseMidway()
        contactSize()
        ambiguousSource()
        scrollAndMomentum()
        typingWhileResting()
        interruptCornerActivity()
        overlappingDevices()
        pairing()
        lateFrames()
        alwaysProtect()
        delayedTap()
        print("TrackpadGuardTests passed")
    }

    static func settingsAndBounds() throws {
        let defaults = TrackpadGuardSettings()
        precondition(!defaults.enabled && defaults.selectedIDs.isEmpty && !defaults.alwaysProtect)
        precondition(defaults.contains(x: 0.2, y: 0.7) && defaults.contains(x: 0.8, y: 0.7))
        precondition(defaults.contains(x: 0, y: 1) && defaults.contains(x: 1, y: 1))
        precondition(defaults.contains(x: -0.001, y: 0.99) && defaults.contains(x: 1.001, y: 1.001))
        precondition(!defaults.contains(x: -1, y: 1) && !defaults.contains(x: 1, y: 2))
        precondition(!defaults.contains(x: 0.201, y: 1) && !defaults.contains(x: 0.95, y: 0.699))
        precondition(!defaults.contains(x: 0, y: 0) && !defaults.contains(x: 1, y: 0))
        precondition(!defaults.contains(x: -.infinity, y: 1) && !defaults.contains(x: 0, y: .nan))
        let old = """
        {"enabled":true,"selectedIDs":["serial/A"],"widthPercent":20,"heightPercent":30,"delayMilliseconds":300}
        """
        var custom = try JSONDecoder().decode(TrackpadGuardSettings.self, from: Data(old.utf8))
        precondition(custom == enabled && !custom.alwaysProtect)
        custom.alwaysProtect = true
        custom.selectedIDs.insert(builtIn.id)
        custom.widthPercent = 25
        custom.heightPercent = 40
        custom.delayMilliseconds = 550
        let restored = try JSONDecoder().decode(TrackpadGuardSettings.self, from: JSONEncoder().encode(custom))
        precondition(restored == custom)
        precondition(restored.contains(x: 0.75, y: 0.6))
        custom.widthPercent = -1
        custom.heightPercent = 101
        custom.delayMilliseconds = 99999
        custom.normalize()
        precondition(custom.widthPercent == 5 && custom.heightPercent == 80 && custom.delayMilliseconds == 1000)
    }

    static func cornerShapes() throws {
        let old = """
        {"enabled":true,"selectedIDs":["serial/A"],"widthPercent":20,"heightPercent":30,"delayMilliseconds":300}
        """
        var settings = try JSONDecoder().decode(TrackpadGuardSettings.self, from: Data(old.utf8))
        precondition(settings.shape == .rectangle)
        settings.widthPercent = 40
        settings.heightPercent = 40
        // 从上角往里走的三个点：三角形最小，扇形居中，矩形最大。左右两角应对称。
        let points: [(inset: Float, shapes: Set<TrackpadCornerShape>)] = [
            (0.19, [.rectangle, .sector, .triangle]), (0.27, [.rectangle, .sector]), (0.3, [.rectangle]), (0.41, [])
        ]
        for shape in [TrackpadCornerShape.rectangle, .sector, .triangle] {
            settings.shape = shape
            for point in points {
                let expected = point.shapes.contains(shape)
                precondition(settings.contains(x: point.inset, y: 1 - point.inset) == expected)
                precondition(settings.contains(x: 1 - point.inset, y: 1 - point.inset) == expected)
            }
            // 三种形状沿两条边都能到达设定的宽和高，贴边略微越界也算在内。
            precondition(settings.contains(x: 0.39, y: 1) && settings.contains(x: 0.61, y: 1))
            precondition(settings.contains(x: 0, y: 0.61) && settings.contains(x: 1, y: 0.61))
            precondition(settings.contains(x: -0.01, y: 1.01) && settings.contains(x: 1.01, y: 1.01))
            precondition(!settings.contains(x: 0.5, y: 1) && !settings.contains(x: 0, y: 0.5))
            let restored = try JSONDecoder().decode(TrackpadGuardSettings.self, from: JSONEncoder().encode(settings))
            precondition(restored == settings && restored.shape == shape)
        }
        settings.shape = .rectangle
        settings.widthPercent = 20
        settings.heightPercent = 30
        precondition(settings == enabled)

        // 形状之外的角落落点应放行，形状之内的照常拦截。
        func blocks(_ inset: Float) -> Bool {
            var options = enabled
            options.shape = .triangle
            options.widthPercent = 40
            options.heightPercent = 40
            var rules = TrackpadGuardRules()
            rules.configure(options, devices: [pad])
            let contact = Contact(identifier: 1, state: 4, x: inset, y: 1 - inset)
            rules.key(now: 0.9)
            return rules.frame(deviceID: pad.touchID, contacts: [contact], now: 1)
        }
        precondition(blocks(0.1) && !blocks(0.3))
    }

    static func devicesAndTiming() {
        var rules = TrackpadGuardRules()
        func tap(_ device: TrackpadDevice, _ sender: UInt64?, _ settings: TrackpadGuardSettings,
                 keyAge: Double = 0.1) -> Bool {
            rules.reset()
            rules.configure(settings, devices: [builtIn, pad])
            rules.key(now: 1 - keyAge)
            rules.frame(deviceID: device.touchID, contacts: [left], now: 1)
            rules.frame(deviceID: device.touchID, contacts: [], now: 1.03)
            return rules.down(number: 1, sender: sender, now: 1.04)
        }
        var settings = enabled
        settings.enabled = false
        precondition(!tap(pad, 20, settings))
        settings.enabled = true
        settings.selectedIDs = []
        precondition(!tap(pad, 20, settings))
        precondition(!tap(builtIn, 10, enabled) && !tap(pad, 10, enabled))
        precondition(!tap(pad, 99, enabled) && !tap(builtIn, nil, enabled))
        precondition(tap(pad, 20, enabled, keyAge: 0) && tap(pad, 21, enabled, keyAge: 0.299))
        precondition(!tap(pad, 20, enabled, keyAge: 0.301) && !tap(pad, 20, enabled, keyAge: -1))
        settings.selectedIDs = [builtIn.id, pad.id]
        settings.delayMilliseconds = 500
        precondition(tap(builtIn, 10, settings, keyAge: 0.45) && tap(pad, 20, settings, keyAge: 0.45))

        // 重连沿用同一偏好，但上一次的触点和 HID 编号都应失效。
        let reconnected = TrackpadDevice(id: pad.id, name: pad.name, touchID: 3, senderIDs: [30])
        rules.reset()
        rules.key(now: 2)
        rules.frame(deviceID: pad.touchID, contacts: [left], now: 2)
        precondition(rules.down(number: 5, sender: 20, now: 2.005))
        rules.configure(enabled, devices: [builtIn, reconnected])
        precondition(!rules.blocksMotion(sender: nil, now: 2.01) && !rules.blocksGesture(sender: nil, now: 2.01))
        precondition(!rules.drag(sender: nil, now: 2.01) && !rules.up(number: 5))
        precondition(!rules.down(number: 2, sender: nil, now: 2.01))
        precondition(rules.frame(deviceID: reconnected.touchID, contacts: [right], now: 2.02))
        precondition(!rules.down(number: 3, sender: 20, now: 2.03))
        precondition(rules.down(number: 4, sender: 30, now: 2.04))
    }

    static func contactSequences() {
        var rules = TrackpadGuardRules()
        rules.configure(enabled, devices: [pad])
        let split = Contact(identifier: 3, state: 4, x: 0.12, y: 0.89)
        // 左右角任意一个接触即可接管。只要还有手指在角落就不放行，增加手指、换手和离场帧都不能触发三指快捷键。
        for first in [[left], [right], [left, right], [left, split], [center, right], [right, center]] {
            rules.reset()
            rules.key(now: 0.75)
            let before = rules.protectedCount
            let frames = [first, [center, right, split], [center, split], [split], []]
            for (index, contacts) in frames.enumerated() {
                let now = 1 + Double(index) * 0.02
                precondition(rules.frame(deviceID: pad.touchID, contacts: contacts, now: now))
                if !contacts.isEmpty {
                    precondition(rules.blocksMotion(sender: 21, now: now + 0.001))
                    precondition(rules.blocksGesture(sender: nil, now: now + 0.001))
                }
            }
            precondition(!rules.blocksMotion(sender: 20, now: 1.081))
            precondition(rules.blocksGesture(sender: 21, now: 1.09))
            precondition(rules.protectedCount == before + 1)
            // 离场后系统迟到的双击，两组按下和松开都必须匹配。
            for number: Int64 in [1, 2] {
                let now = 1.08 + Double(number) * 0.01
                precondition(rules.down(number: number, sender: nil, now: now))
                precondition(rules.outcome == .blocked)
                precondition(rules.up(number: number))
            }
            precondition(rules.protectedCount == before + 1)
            precondition(!rules.blocksGesture(sender: 20, now: 1.19))
            rules.frame(deviceID: pad.touchID, contacts: [], now: 2)
            precondition(!rules.down(number: 3, sender: 20, now: 2.01))
        }
        // 保护窗口还没到期，但新的接触从中央开始，不继承上一段的锁。
        rules.reset()
        rules.key(now: 2.99)
        precondition(rules.frame(deviceID: pad.touchID, contacts: [left], now: 3))
        precondition(rules.frame(deviceID: pad.touchID, contacts: [], now: 3.02))
        precondition(!rules.frame(deviceID: pad.touchID, contacts: [center], now: 3.04))
        precondition(rules.frame(deviceID: pad.touchID, contacts: [left], now: 3.06))
        precondition(rules.blocksMotion(sender: 20, now: 3.07) && rules.blocksGesture(sender: 20, now: 3.07))
        precondition(rules.down(number: 4, sender: 20, now: 3.07))
        precondition(rules.outcome == .blocked)
        precondition(rules.up(number: 4))
        rules.key(now: 3.08)
        precondition(rules.blocksMotion(sender: nil, now: 3.09))
        precondition(rules.frame(deviceID: pad.touchID, contacts: [center], now: 3.10))
        precondition(rules.frame(deviceID: pad.touchID, contacts: [], now: 3.11))
    }

    static func releaseMidway() {
        func at(_ x: Float, _ y: Float = 0.9, id: Int32 = 1) -> Contact {
            Contact(identifier: id, state: 4, x: x, y: y)
        }
        var rules = TrackpadGuardRules()
        // now 为 1 时距最后一次按键 0.1 秒，保护到 1.2 为止。
        func start(_ contacts: [Contact], always: Bool = false) {
            var options = enabled
            options.alwaysProtect = always
            rules = TrackpadGuardRules()
            rules.configure(options, devices: [pad, builtIn])
            if !always { rules.key(now: 0.9) }
            precondition(rules.frame(deviceID: 2, contacts: contacts, now: 1) && rules.blocksMotion(sender: 20, now: 1))
        }
        /// 送一帧，返回这时指针是否仍被拦住。
        func held(_ contacts: [Contact], _ now: Double) -> Bool {
            rules.frame(deviceID: 2, contacts: contacts, now: now)
            return rules.blocksMotion(sender: 20, now: now)
        }

        // 一直在保护区里移动，时间一到就放行，不用抬手。
        start([at(0.05)])
        precondition(held([at(0.10)], 1.1) && held([at(0.12)], 1.19) && !held([at(0.121)], 1.21))
        precondition(!rules.hasProtectedInput && !rules.blocksGesture(sender: 20, now: 1.21))
        precondition(!rules.scroll(sender: 20, now: 1.21, momentum: 0))
        precondition(!rules.down(number: 1, sender: 20, now: 1.22) && rules.outcome == .outsideWindow)
        precondition(!rules.up(number: 1))
        // 放行后又打字：还在角落就重新接管，已经移出就不再打扰。
        rules.key(now: 1.3)
        precondition(rules.blocksMotion(sender: 20, now: 1.3) && held([at(0.121)], 1.31))
        precondition(!held([at(0.4)], 1.32))
        rules.key(now: 1.33)
        precondition(!held([at(0.41)], 1.34))
        // 时间没到就移出保护区，同样立即放行；时间内回到角落再接管。
        start([at(0.15)])
        precondition(held([at(0.19)], 1.02) && !held([at(0.21)], 1.03))
        precondition(held([at(0.19)], 1.05))
        // 中途放行的接触，直到离场都不能算作三指轻点，下一段恢复正常。
        start([at(0.15)])
        precondition(!held([at(0.3)], 1.02) && rules.frame(deviceID: 2, contacts: [at(0.3)], now: 1.03))
        precondition(rules.frame(deviceID: 2, contacts: [], now: 1.04))
        precondition(!rules.frame(deviceID: 2, contacts: [center], now: 1.05))

        // 手掌搁着只有微小晃动，或在保护区边缘晃动，超时后仍拦住，抬手时的点击也拦住。
        for x: Float in [0.1, 0.199] {
            start([at(x)])
            for tick in 1...40 {
                precondition(held([at(x + (tick % 2 == 0 ? 0.004 : -0.004))], 1 + Double(tick) * 0.05))
            }
            rules.frame(deviceID: 2, contacts: [], now: 3.02)
            precondition(rules.down(number: 2, sender: 20, now: 3.1) && rules.up(number: 2))
        }
        // 打字期间手掌慢慢挪动不累计，每次按键重新算起点。
        start([at(0.02)])
        for tick in 1...8 {
            let now = 1 + Double(tick) * 0.2
            rules.key(now: now - 0.01)
            precondition(held([at(0.02 + Float(tick) * 0.02)], now))
        }
        precondition(held([at(0.185)], 3))
        // 手掌搁在角落、另一根手指在中间移动：打字时拦住，时间到了放行。
        start([left])
        precondition(held([left, at(0.5, id: 7)], 1.05) && held([left, at(0.6, id: 7)], 1.1))
        precondition(!held([left, at(0.61, id: 7)], 1.25))
        // 手掌抬起、只剩中间的手指时，编号不同的触点不能误算成移动。
        start([left])
        precondition(held([left, at(0.5, id: 7)], 1.05) && held([at(0.5, id: 7)], 1.1) && !held([at(0.54, id: 7)], 1.12))

        // 始终保护没有时限：在角落里移动一直拦住，移出后放行，滑回来再拦。
        start([at(0.05)], always: true)
        precondition(held([at(0.15)], 9) && !held([at(0.25)], 9.01) && held([at(0.15)], 9.02))

        // 被吞掉的按下，拖动吞到松开为止。应用已收到的按下，放行后拖动可以继续。
        start([at(0.1)])
        precondition(rules.down(number: 3, sender: 20, now: 1.01))
        precondition(!held([at(0.3)], 1.02) && rules.drag(sender: 20, now: 1.03) && rules.up(number: 3))
        rules = TrackpadGuardRules()
        rules.configure(enabled, devices: [pad, builtIn])
        rules.frame(deviceID: 2, contacts: [at(0.1)], now: 1)
        precondition(!rules.down(number: 4, sender: 20, now: 1.01))
        rules.key(now: 1.02)
        precondition(held([at(0.1)], 1.03) && rules.drag(sender: 20, now: 1.03))
        precondition(!held([at(0.3)], 1.04) && !rules.drag(sender: 20, now: 1.05) && !rules.up(number: 4))
    }

    static func contactSize() {
        func finger(_ x: Float, id: Int32 = 1) -> Contact { Contact(identifier: id, state: 4, x: x, y: 0.9, size: 7) }
        func palm(_ x: Float, id: Int32 = 2) -> Contact { Contact(identifier: id, state: 4, x: x, y: 0.9, size: 14) }
        var rules = TrackpadGuardRules()
        func start(_ contacts: [Contact], always: Bool = false) {
            var options = enabled
            options.alwaysProtect = always
            rules = TrackpadGuardRules()
            rules.configure(options, devices: [pad, builtIn])
            if !always { rules.key(now: 0.9) }
            precondition(rules.frame(deviceID: 2, contacts: contacts, now: 1) && rules.blocksMotion(sender: 20, now: 1))
        }
        func held(_ contacts: [Contact], _ now: Double) -> Bool {
            rules.frame(deviceID: 2, contacts: contacts, now: now)
            return rules.blocksMotion(sender: 20, now: now)
        }

        // 手指在保护时间内一移动就放行。没有移动的轻点仍拦住。
        start([finger(0.05)])
        precondition(held([finger(0.059)], 1.02) && !held([finger(0.06)], 1.03))
        // 距离按毫米算，横向和纵向一样远。
        let y = 0.9 - 1.4 / pad.surface.y
        start([finger(0.05)])
        precondition(held([Contact(identifier: 1, state: 4, x: 0.05, y: y, size: 7)], 1.02))
        precondition(!held([Contact(identifier: 1, state: 4, x: 0.05, y: y - 0.2 / pad.surface.y, size: 7)], 1.03))
        precondition(!rules.down(number: 1, sender: 20, now: 1.04) && !rules.up(number: 1))
        start([finger(0.05)])
        rules.frame(deviceID: 2, contacts: [], now: 1.05)
        precondition(rules.down(number: 2, sender: 20, now: 1.06) && rules.up(number: 2))
        // 放行后手掌又搭上角落，在保护时间内重新接管。
        start([finger(0.05)])
        precondition(!held([finger(0.1)], 1.02) && held([finger(0.1), palm(0.9)], 1.03))

        // 手掌在保护区里怎么滑、过多久都拦住，滑出去才放行。
        start([palm(0.02)])
        precondition(held([palm(0.1)], 1.1) && held([palm(0.19)], 5) && !held([palm(0.22)], 5.1))
        // 手掌边上的小碎片滑动不算手指，超时后也不算。
        start([palm(0.15), finger(0.02)])
        precondition(held([palm(0.15), finger(0.1)], 1.1) && held([palm(0.15), finger(0.12)], 3))
        // 手掌搁着，另一只手在保护区外移动：打字时拦住，停下后放行。
        start([palm(0.1), finger(0.5)])
        precondition(held([palm(0.1), finger(0.6)], 1.1) && !held([palm(0.1), finger(0.61)], 1.25))
        // 再打字，搁着的手掌立即重新接管。
        rules.key(now: 1.3)
        precondition(rules.blocksMotion(sender: 20, now: 1.3))

        // 始终保护不分手指和手掌，在角落里都不放行。
        start([finger(0.05)], always: true)
        precondition(held([finger(0.15)], 9) && !held([finger(0.25)], 9.1))
    }

    static func ambiguousSource() {
        var rules = TrackpadGuardRules()
        rules.configure(enabled, devices: [pad, builtIn])
        rules.key(now: 0.9)
        precondition(rules.frame(deviceID: pad.touchID, contacts: [right], now: 1))
        // 无来源但只有一块板活跃，按压尚未抬手时就能识别。
        precondition(rules.blocksMotion(sender: nil, now: 1.01) && rules.blocksGesture(sender: nil, now: 1.01))
        precondition(rules.down(number: 1, sender: nil, now: 1.01))
        precondition(rules.up(number: 1))
        precondition(!rules.frame(deviceID: builtIn.touchID, contacts: [right], now: 1.02))
        for sender: UInt64? in [10, 99, nil] {
            precondition(!rules.blocksMotion(sender: sender, now: 1.03))
            precondition(!rules.blocksGesture(sender: sender, now: 1.03))
            precondition(!rules.scroll(sender: sender, now: 1.03, momentum: 0))
            precondition(!rules.down(number: 2, sender: sender, now: 1.03))
            precondition(rules.outcome == (sender == nil ? .ambiguous : .sourceMismatch))
            precondition(!rules.up(number: 2))
        }
        precondition(rules.blocksMotion(sender: 20, now: 1.04))
        precondition(rules.blocksGesture(sender: 21, now: 1.04))
        precondition(rules.down(number: 3, sender: 20, now: 1.04))
        precondition(rules.up(number: 3))
        // 已知设备可保留长按状态，但不能再将来源不明的移动归给过期触点。
        precondition(!rules.blocksMotion(sender: nil, now: 1.2))
        precondition(rules.blocksMotion(sender: 20, now: 1.2))
    }

    static func scrollAndMomentum() {
        var rules = TrackpadGuardRules()
        rules.configure(enabled, devices: [pad, builtIn])
        rules.key(now: 0.8)
        precondition(rules.frame(deviceID: pad.touchID, contacts: [left, right], now: 1))
        precondition(rules.scroll(sender: 20, now: 1.01, momentum: 0))
        precondition(rules.frame(deviceID: pad.touchID, contacts: [], now: 1.02))
        precondition(rules.scroll(sender: 20, now: 1.03, momentum: 1))
        precondition(!rules.scroll(sender: 99, now: 1.04, momentum: 2))
        precondition(!rules.scroll(sender: 10, now: 1.05, momentum: 2))
        for tick in 1...10 {
            precondition(rules.scroll(sender: 20, now: 1.03 + Double(tick) * 0.05, momentum: 2))
        }
        precondition(rules.scroll(sender: 20, now: 1.54, momentum: 3))
        precondition(!rules.scroll(sender: 20, now: 1.6, momentum: 0))
        precondition(!rules.scroll(sender: 20, now: 1.62, momentum: 1))
        rules.key(now: 2)
        precondition(rules.frame(deviceID: pad.touchID, contacts: [left], now: 2))
        precondition(rules.scroll(sender: nil, now: 2.01, momentum: 0))
        rules.reset()
        precondition(!rules.scroll(sender: 20, now: 2.02, momentum: 1))
    }

    static func typingWhileResting() {
        var rules = TrackpadGuardRules()
        rules.configure(enabled, devices: [pad, builtIn])
        // 落掌和压下分别发生在打字之前和结束一秒后，期间窗口刷新不丢保护。
        precondition(!rules.frame(deviceID: pad.touchID, contacts: [right], now: 1))
        rules.key(now: 1.01)
        for tick in 1...20 {
            let now = 1 + Double(tick) * 0.05
            precondition(rules.frame(deviceID: pad.touchID, contacts: [right], now: now))
            if tick == 15 { rules.configure(enabled, devices: [pad, builtIn]) }
        }
        precondition(rules.down(number: 1, sender: 20, now: 2.01))
        precondition(rules.up(number: 1))
        precondition(rules.frame(deviceID: pad.touchID, contacts: [], now: 2.02))
        precondition(!rules.frame(deviceID: pad.touchID, contacts: [right], now: 2.03))
        precondition(!rules.down(number: 2, sender: 20, now: 2.04))
        precondition(rules.outcome == .outsideWindow)
        // 已交给应用的按下只能接管后续拖动，不能吃掉松开，避免应用一直认为鼠标按住。
        rules.key(now: 2.05)
        precondition(!rules.drag(sender: 99, now: 2.06))
        precondition(rules.drag(sender: 20, now: 2.07))
        precondition(rules.outcome == .continuation)
        precondition(!rules.up(number: 2))
    }

    static func overlappingDevices() {
        var rules = TrackpadGuardRules()
        rules.configure(enabled, devices: [pad, builtIn])
        // 抬起后再打字，不能追溯到已经结束、原本未保护的接触。
        rules.frame(deviceID: 2, contacts: [right], now: 1)
        rules.frame(deviceID: 2, contacts: [], now: 1.02)
        rules.key(now: 1.04)
        precondition(!rules.down(number: 1, sender: nil, now: 1.05))
        precondition(!rules.up(number: 1) && rules.protectedCount == 0)
        // 手早已停在角落，没有第二帧和点击，第一次按键即接管。
        rules.frame(deviceID: 2, contacts: [left], now: 2)
        rules.key(now: 5)
        precondition(rules.blocksMotion(sender: 20, now: 5.01))
        precondition(rules.down(number: 2, sender: 20, now: 5.02))
        precondition(!rules.down(number: 3, sender: 99, now: 5.03))
        precondition(!rules.up(number: 3) && rules.up(number: 2))
        rules.frame(deviceID: 2, contacts: [left], now: 5.04)
        precondition(!rules.blocksMotion(sender: nil, now: 5.05))
        precondition(rules.blocksMotion(sender: 20, now: 5.05))
        rules.frame(deviceID: 2, contacts: [], now: 5.06)
        precondition(!rules.hasProtectedInput)
    }

    static func interruptCornerActivity() {
        var rules = TrackpadGuardRules()
        rules.configure(enabled, devices: [pad, builtIn])
        rules.frame(deviceID: 2, contacts: [left], now: 1)
        precondition(!rules.down(number: 17, sender: 20, now: 1.01))
        rules.frame(deviceID: 2, contacts: [center], now: 1.03)
        precondition(!rules.drag(sender: 20, now: 1.04))
        // 先从角落拖出，再打字。只阻断后续拖动，不能在应用中留下按住状态。
        rules.key(now: 1.05)
        precondition(rules.drag(sender: 20, now: 1.06))
        precondition(rules.blocksMotion(sender: 20, now: 1.07))
        precondition(!rules.drag(sender: 99, now: 1.08))
        precondition(!rules.up(number: 17))
        rules.frame(deviceID: 2, contacts: [], now: 1.1)
        precondition(!rules.hasProtectedInput)

        rules.frame(deviceID: 2, contacts: [right], now: 2)
        precondition(!rules.scroll(sender: 20, now: 2.01, momentum: 0))
        rules.frame(deviceID: 2, contacts: [], now: 2.02)
        precondition(!rules.scroll(sender: 20, now: 2.03, momentum: 1))
        rules.key(now: 2.04)
        precondition(rules.scroll(sender: 20, now: 2.05, momentum: 2))
        precondition(rules.scroll(sender: 20, now: 2.06, momentum: 3))
        rules.frame(deviceID: 2, contacts: [center], now: 3)
        rules.key(now: 3.01)
        precondition(!rules.blocksMotion(sender: 20, now: 3.02))
        precondition(!rules.scroll(sender: 20, now: 3.03, momentum: 0))
    }

    static func pairing() {
        var rules = TrackpadGuardRules()
        rules.configure(enabled, devices: [pad, builtIn])
        rules.key(now: 0.9)
        precondition(rules.frame(deviceID: pad.touchID, contacts: [right], now: 1))
        precondition(rules.down(number: 6, sender: 20, now: 1.01, button: .right))
        precondition(rules.down(number: 7, sender: 20, now: 1.02))
        precondition(rules.pressure(sender: 21) && rules.pressure(sender: nil))
        precondition(!rules.pressure(sender: 10) && !rules.pressure(sender: 99))
        precondition(!rules.drag(sender: 10, now: 1.03) && !rules.drag(sender: 99, now: 1.04))
        precondition(rules.frame(deviceID: pad.touchID, contacts: [center], now: 1.05))
        precondition(rules.frame(deviceID: pad.touchID, contacts: [], now: 1.06))
        precondition(rules.drag(sender: 21, now: 3) && rules.drag(sender: nil, now: 4))
        precondition(!rules.up(number: 8) && rules.up(number: 7))
        precondition(!rules.drag(sender: 20, now: 4.01) && !rules.up(number: 7))
        precondition(rules.drag(sender: nil, now: 4.02, button: .right))
        precondition(rules.up(number: 6, button: .right))
        precondition(!rules.drag(sender: 20, now: 4.03, button: .right))
        // 模拟唤醒时清空触点、拖动和压力状态。
        rules.key(now: 4.99)
        rules.frame(deviceID: pad.touchID, contacts: [left], now: 5)
        precondition(rules.down(number: 9, sender: 20, now: 5.01))
        rules.reset()
        precondition(!rules.pressure(sender: 20) && !rules.up(number: 9))
        precondition(rules.outcome == nil && !rules.hasCorner(at: 5.02))
        precondition(!rules.blocksMotion(sender: nil, now: 5.02))
        precondition(!rules.blocksGesture(sender: 20, now: 5.02))
    }

    static func lateFrames() {
        var rules = TrackpadGuardRules()
        rules.configure(enabled, devices: [pad, builtIn])
        // 按下比触点早 8 毫秒，长按三秒以后才开始拖动。
        rules.key(now: 0.9)
        precondition(!rules.down(number: 1, sender: 20, now: 1))
        for tick in 0...60 {
            let now = 1.008 + Double(tick) * 0.05
            precondition(rules.frame(deviceID: pad.touchID, contacts: [right], now: now))
        }
        precondition(!rules.drag(sender: 99, now: 4.01))
        precondition(rules.drag(sender: 20, now: 4.02))
        precondition(rules.pressure(sender: 20) && !rules.up(number: 1))
        for sender: UInt64 in [10, 99] {
            rules.reset()
            rules.key(now: 4.9)
            precondition(!rules.down(number: 2, sender: sender, now: 5))
            rules.frame(deviceID: pad.touchID, contacts: [left], now: 5.01)
            precondition(!rules.drag(sender: sender, now: 5.02) && !rules.up(number: 2))
        }
    }

    static func delayedTap() {
        var settings = enabled
        settings.alwaysProtect = true
        var rules = TrackpadGuardRules()
        rules.configure(settings, devices: [pad, builtIn])
        precondition(rules.needsFrame(sender: 20, now: 1) == 2)
        for sender: UInt64? in [nil, 10, 99] {
            precondition(rules.needsFrame(sender: sender, now: 1) == nil)
        }
        for ms in [100, 150, 212, 215, 216, 217, 224, 226, 250, 300, 350] {
            rules.reset()
            precondition(rules.frame(deviceID: 2, contacts: [right], now: 1))
            precondition(rules.needsFrame(sender: 20, now: 1.01) == nil)
            precondition(rules.frame(deviceID: 2, contacts: [], now: 1.02))
            let now = 1.02 + Double(ms) / 1000
            for sender: UInt64? in [nil, 10, 99] {
                precondition(!rules.down(number: 1, sender: sender, now: now))
            }
            precondition(rules.down(number: 2, sender: 20, now: now))
            precondition(rules.up(number: 2))
            precondition(!rules.down(number: 3, sender: 20, now: 1.55))
        }
        rules.reset()
        rules.frame(deviceID: 2, contacts: [left], now: 2)
        rules.frame(deviceID: 2, contacts: [], now: 2.02)
        precondition(rules.needsFrame(sender: 20, now: 2.04) == 2)
        precondition(!rules.frame(deviceID: 2, contacts: [center], now: 2.05))
        precondition(!rules.down(number: 4, sender: 20, now: 2.06))
        precondition(!rules.up(number: 4))
        precondition(rules.frame(deviceID: 2, contacts: [left], now: 2.07))
        precondition(rules.down(number: 5, sender: 20, now: 2.08))
        rules.reset()
        rules.frame(deviceID: 2, contacts: [center], now: 3)
        rules.frame(deviceID: 2, contacts: [], now: 3.01)
        precondition(rules.needsFrame(sender: 20, now: 3.2) == 2)
        rules.frame(deviceID: 2, contacts: [right], now: 3.208)
        precondition(rules.down(number: 6, sender: 20, now: 3.209, receivedAt: 3.2))
        precondition(rules.drag(sender: 20, now: 3.25) && rules.up(number: 6))
        for extra in [[center,right], [center,center,right]] {
            rules.reset()
            precondition(!rules.frame(deviceID: 2, contacts: [center], now: 4))
            precondition(rules.frame(deviceID: 2, contacts: extra, now: 4.01))
            precondition(rules.blocksGesture(sender: 20, now: 4.02))
            precondition(rules.scroll(sender: 20, now: 4.03, momentum: 0))
            precondition(rules.frame(deviceID: 2, contacts: [center], now: 4.04))
            precondition(rules.frame(deviceID: 2, contacts: [], now: 4.05))
        }
    }

    static func alwaysProtect() {
        var rules = TrackpadGuardRules()
        var settings = enabled
        settings.alwaysProtect = true
        rules.configure(settings, devices: [pad, builtIn])
        precondition(rules.frame(deviceID: pad.touchID, contacts: [left], now: 1))
        precondition(rules.down(number: 1, sender: 20, now: 1.01))
        precondition(rules.up(number: 1))
        precondition(rules.frame(deviceID: pad.touchID, contacts: [], now: 1.1))
        precondition(!rules.frame(deviceID: builtIn.touchID, contacts: [right], now: 2))
        precondition(!rules.down(number: 2, sender: 10, now: 2.01))
        precondition(!rules.frame(deviceID: pad.touchID, contacts: [center], now: 3))
        precondition(!rules.down(number: 3, sender: 20, now: 3.01))
        settings.enabled = false
        rules.configure(settings, devices: [pad])
        rules.key(now: 4)
        precondition(!rules.frame(deviceID: pad.touchID, contacts: [left], now: 4.01))
        precondition(!rules.blocksMotion(sender: 20, now: 4.02) && !rules.blocksGesture(sender: nil, now: 4.02))
        precondition(!rules.down(number: 4, sender: 20, now: 4.02))
    }
}
