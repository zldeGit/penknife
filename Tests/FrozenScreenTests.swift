import AppKit
import IOSurface

// swiftc Toolbox/Core/{Log,FloatingPanel,PasteboardGuard}.swift Toolbox/Core/HotKey/{HotKeyCenter,KeyCombo,KeySender,ShortcutBindings,SideHotKeyTap,ThreeFingerTapMonitor}.swift Toolbox/Tools/Screenshot/{RegionCapture,FrozenEdges,ElementDetector,SelectionOverlay,SelectionLayers}.swift Tests/FrozenScreenTests.swift -o build/FrozenScreenTests && build/FrozenScreenTests
@main
struct FrozenScreenTests {
    @MainActor
    static func main() {
        for scale in [1, 2] {
            let frame = CGRect(x: -100, y: 40, width: 60, height: 40)
            let desktop = canvas(width: 60 * scale, height: 40 * scale)
            desktop.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            let bounds = CGRect(origin: .zero, size: frame.size)
            desktop.setFillColor(NSColor.black.cgColor)
            desktop.fill(bounds)
            let tooltip = CGRect(x: 9, y: 30, width: 17, height: 6)
            desktop.setFillColor(NSColor.white.cgColor)
            desktop.fill(tooltip)
            let frozen = FrozenScreen(frame: frame, image: desktop.makeImage()!)

            // 模拟移开鼠标后提示消失、桌面改变，然后才松开鼠标完成选区。
            desktop.setFillColor(NSColor.black.cgColor)
            desktop.fill(bounds)
            let shot = frozen.screenshot(in: tooltip)!
            precondition(shot.screenRect == CGRect(x: -91, y: 70, width: 17, height: 6))
            precondition(shot.image.size == tooltip.size)
            precondition(shot.cgImage.width == 17 * scale && shot.cgImage.height == 6 * scale)
            precondition(allPixels(of: shot.cgImage, equal: 255))
            let below = frozen.screenshot(in: tooltip.offsetBy(dx: 0, dy: -26))!
            precondition(allPixels(of: below.cgImage, equal: 0))

            let entire = frozen.screenshot(in: bounds)!
            precondition(entire.screenRect == frame && entire.cgImage === frozen.image)
            let edge = frozen.screenshot(in: CGRect(x: -2, y: 36, width: 6, height: 10))!
            precondition(edge.screenRect == CGRect(x: -100, y: 76, width: 4, height: 4))
            precondition(edge.cgImage.width == 4 * scale && edge.cgImage.height == 4 * scale)
            precondition(frozen.screenshot(in: .zero) == nil)
            precondition(frozen.screenshot(in: bounds.offsetBy(dx: 60, dy: 0)) == nil)
        }
        checkWindowDetection()
        checkSelectionAfterDismissal()
        checkVisualBounds()
        checkSelectionLayers()
        print("FrozenScreenTests passed")
    }

    @MainActor
    private static func checkSelectionLayers() {
        for scale in [1, 2] {
            let size = CGSize(width: 480, height: 320)
            let frame = CGRect(origin: CGPoint(x: -480, y: 60), size: size)
            let rect = CGRect(x: 50, y: 120, width: 380, height: 150)
            let width = Int(size.width) * scale, height = Int(size.height) * scale
            let desktop = canvas(width: width, height: height)
            desktop.setFillColor(NSColor.white.cgColor)
            desktop.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // 在选区里交替画单个物理像素宽的黑白线，任何降采样或缩放都会改变结果。
            desktop.setFillColor(NSColor.black.cgColor)
            for i in 0..<32 {
                desktop.fill(CGRect(x: 80 * scale + 2 * i, y: 210 * scale, width: 1, height: 10 * scale))
            }
            let screen = FrozenScreen(frame: frame, image: desktop.makeImage()!)
            let artwork = SelectionLayers(screen: screen)
            let background = artwork.root.contents as AnyObject
            if let surface = background as? IOSurface {
                precondition(surface.width == width && surface.height == height)
            } else {
                precondition(background === screen.image)
            }
            var reads = 0
            func sample() -> (hex: String, color: NSColor) {
                reads += 1
                return ("#FFFFFF", .white)
            }
            let point = CGPoint(x: 200, y: 200)
            for _ in 0..<3 {
                artwork.update(rect: rect, dragging: false, mouse: point, color: sample())
            }
            precondition(reads == 1)
            artwork.update(rect: rect, dragging: true, mouse: .zero, color: sample())
            precondition(reads == 1)
            precondition((artwork.root.contents as AnyObject) === background)
            let output = canvas(width: width, height: height)
            output.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            artwork.root.render(in: output)
            let pixels = output.data!.assumingMemoryBound(to: UInt8.self)
            func red(_ x: Int, _ y: Int) -> UInt8 {
                pixels[(height - 1 - y * scale) * output.bytesPerRow + x * 4]
            }
            precondition(red(90 * scale, 160) == 255)
            for (x, y) in [(10, 160), (470, 160), (90, 300), (90, 50)] {
                precondition((180...188).contains(red(x * scale, y)))
            }
            for i in 0..<64 {
                precondition(red(80 * scale + i, 215) == (i.isMultiple(of: 2) ? 0 : 255))
            }
            artwork.update(rect: nil, dragging: false, mouse: nil, color: sample())
            precondition(reads == 1)
            artwork.clearImage()
            precondition(artwork.root.contents == nil)
            screen.discardEdgeCache()
            let shot = screen.screenshot(in: rect)!
            let copy = canvas(width: shot.cgImage.width, height: shot.cgImage.height)
            copy.draw(shot.cgImage, in: CGRect(x: 0, y: 0, width: copy.width, height: copy.height))
            let original = desktop.data!, result = copy.data!
            for row in 0..<copy.height {
                let offset = (height - Int(rect.maxY) * scale + row) * desktop.bytesPerRow + Int(rect.minX) * scale * 4
                precondition(memcmp(original + offset, result + row * copy.bytesPerRow, copy.width * 4) == 0)
            }
        }
    }

    private static func checkWindowDetection() {
        func window(_ layer: NSWindow.Level, pid: pid_t, alpha: Double = 1) -> DetectedWindow? {
            let info: [String: Any] = [
                kCGWindowOwnerPID as String: pid,
                kCGWindowLayer as String: layer.rawValue,
                kCGWindowAlpha as String: alpha,
                kCGWindowBounds as String: ["X": -900, "Y": 0, "Width": 800, "Height": 320]
            ]
            return DetectedWindow(info: info, primaryHeight: 1000, ownPID: 10, frontPID: 20)
        }

        // 下拉终端展开时和展开后可能在不同层，都应排在后面的普通窗口之前。
        for level in [NSWindow.Level.popUpMenu, .floating] {
            let terminal = window(level, pid: 20)
            precondition(terminal?.isFloating == true)
            precondition(terminal?.rect == CGRect(x: -900, y: 680, width: 800, height: 320))
            precondition(window(level, pid: 30)?.isFloating == true)
        }
        precondition(window(.modalPanel, pid: 20)?.isFloating == true)
        precondition(window(.modalPanel, pid: 30) == nil)
        precondition(window(.normal, pid: 30)?.isFloating == false)
        precondition(window(.normal, pid: 10) == nil)
        precondition(window(.floating, pid: 20, alpha: 0) == nil)
        precondition(window(.screenSaver, pid: 20) == nil)
    }

    @MainActor
    private static func checkSelectionAfterDismissal() {
        let frame = CGRect(x: -800, y: 0, width: 800, height: 600)
        let screen = FrozenScreen(frame: frame, image: canvas(width: 800, height: 600).makeImage()!)
        func window(_ layer: NSWindow.Level, pid: pid_t, y: Int, height: Int) -> DetectedWindow {
            let info: [String: Any] = [
                kCGWindowOwnerPID as String: pid,
                kCGWindowLayer as String: layer.rawValue,
                kCGWindowBounds as String: ["X": -760, "Y": y, "Width": 720, "Height": height]
            ]
            return DetectedWindow(info: info, primaryHeight: 600, ownPID: 10, frontPID: 20)!
        }
        let page = window(.normal, pid: 20, y: 0, height: 560)
        let terminal = window(.floating, pid: 30, y: 0, height: 260)
        let point = CGPoint(x: -500, y: 500)
        var visible = [terminal, page]
        let overlay = SelectionLayout(windows: visible, mouse: point)
        visible.removeFirst()
        let hit = overlay.candidates(at: point, on: screen)
        precondition(hit.first == CGRect(x: 40, y: 340, width: 720, height: 260))
        precondition(screen.screenshot(in: hit[0])?.screenRect == terminal.rect)

        let layout = SelectionLayout(windows: visible, mouse: point)
        let item = CGRect(x: -540, y: 480, width: 120, height: 30)
        let neighbor = item.offsetBy(dx: 0, dy: -40)
        let menu = CGRect(x: -550, y: 420, width: 160, height: 110)
        var controls = [item, neighbor, menu]
        layout.captureElements { mouse, pid, bounds in
            precondition(mouse == point && pid == page.pid && bounds == page.rect)
            return controls
        }
        // 原页面和子菜单全都消失，移开指针再返回时仍可逐层选到菜单项、菜单、窗口、屏幕。
        visible.removeAll()
        controls.removeAll()
        precondition(layout.candidates(at: CGPoint(x: -500, y: 450), on: screen).first ==
                     neighbor.offsetBy(dx: 800, dy: 0))
        let expected = [item, menu, page.rect, frame].map { $0.offsetBy(dx: 800, dy: 0) }
        precondition(layout.candidates(at: point, on: screen) == expected)
    }

    @MainActor
    private static func checkVisualBounds() {
        for scale in [1, 2] {
            let frame = CGRect(x: -640, y: 180, width: 640, height: 480)
            let desktop = canvas(width: 640 * scale, height: 480 * scale)
            desktop.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            let bounds = CGRect(origin: .zero, size: frame.size)
            let layout = SelectionLayout(windows: [], mouse: .zero)
            for rect in [CGRect(x: 80, y: 270, width: 480, height: 210),
                         CGRect(x: 232, y: 155, width: 124, height: 80)] {
                desktop.setFillColor(NSColor.black.cgColor)
                desktop.fill(bounds)
                desktop.setFillColor(NSColor.white.cgColor)
                desktop.fill(rect)
                // 模拟密集的终端文字，短笔画不应当盖过整块面板的边界。
                desktop.setFillColor(NSColor.black.cgColor)
                for row in 0..<Int((rect.height - 20) / 18) {
                    for column in 0..<Int((rect.width - 20) / 22) {
                        desktop.fill(CGRect(x: Int(rect.minX) + 10 + column * 22,
                                            y: Int(rect.minY) + 10 + row * 18, width: 15, height: 9))
                    }
                }
                let frozen = FrozenScreen(frame: frame, image: desktop.makeImage()!)
                for i in 0..<128 {
                    let mouse = CGPoint(x: frame.minX + rect.minX + CGFloat((i * 17) % Int(rect.width)),
                                        y: frame.minY + rect.minY + CGFloat((i * 19) % Int(rect.height)))
                    precondition(layout.candidates(at: mouse, on: frozen) == [rect, bounds])
                }
                precondition(frozen.rectangle(at: frame.origin) == nil)
            }
            desktop.setFillColor(NSColor.black.cgColor)
            desktop.fill(bounds)
            desktop.setFillColor(NSColor.white.cgColor)
            desktop.fill(CGRect(x: 50, y: 250, width: 460, height: 2))
            let flat = FrozenScreen(frame: frame, image: desktop.makeImage()!)
            precondition(flat.rectangle(at: CGPoint(x: frame.midX, y: frame.midY)) == nil)
        }
    }

    private static func canvas(width: Int, height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    private static func allPixels(of image: CGImage, equal value: UInt8) -> Bool {
        let context = canvas(width: image.width, height: image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        for row in 0..<image.height {
            for col in 0..<image.width {
                let i = row * context.bytesPerRow + col * 4
                if data[i] != value || data[i + 1] != value || data[i + 2] != value || data[i + 3] != 255 {
                    return false
                }
            }
        }
        return true
    }
}
