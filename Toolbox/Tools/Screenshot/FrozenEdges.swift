import AppKit

/// 在定格画面中找包住指针的矩形。只比较边缘两侧的颜色，不依赖原窗口还在。
struct FrozenEdges {
    private let bitmap: CGContext

    init?(image: CGImage, size: CGSize) {
        let width = Int(size.width), height = Int(size.height)
        guard width > 0, height > 0, let bitmap = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        // 高清屏降到点坐标时禁止插值，避免一条直边变成多条、蓝框向内缩一圈。
        bitmap.interpolationQuality = .none
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        self.bitmap = bitmap
    }

    func rectangle(at point: CGPoint) -> CGRect? {
        let width = bitmap.width, height = bitmap.height, stride = bitmap.bytesPerRow
        guard let data = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        defer { withExtendedLifetime(bitmap) {} }
        let x = min(max(Int(point.x), 0), width - 1)
        let y = min(max(height - 1 - Int(point.y), 0), height - 1)

        func different(_ i: Int, _ j: Int) -> Bool {
            abs(Int(data[i]) - Int(data[j])) + abs(Int(data[i + 1]) - Int(data[j + 1]))
                + abs(Int(data[i + 2]) - Int(data[j + 2])) >= 36
        }
        func vertical(_ x: Int, _ y: Int) -> Bool {
            let i = y * stride + x * 4
            return different(i - 4, i)
        }
        func horizontal(_ y: Int, _ x: Int) -> Bool {
            let i = y * stride + x * 4
            return different(i - stride, i)
        }

        // 沿十字线向四周找连续的直边。跳过文字笔画和噪点，限制候选数。
        func lines(_ start: Int, _ direction: Int, _ limit: Int, _ across: Int, _ length: Int,
                   _ edge: (Int, Int) -> Bool) -> [Int] {
            var result: [Int] = []
            var p = direction > 0 ? start + 1 : start
            while p > 0, p < limit, result.count < 4 {
                if edge(p, across) {
                    // 两边连起来至少延伸 18 个点。靠近角落时，单侧够长也算。
                    var run = 1
                    for step in [-2, 2] {
                        var a = across + step
                        while run < 10, a >= 0, a < length, edge(p, a) {
                            run += 1
                            a += step
                        }
                    }
                    if run >= 10 {
                        result.append(p)
                        p += 2 * direction
                    }
                }
                p += direction
            }
            result.append(direction > 0 ? limit : 0)
            return result
        }

        // 再沿每条边验证全长，排除恰好在鼠标附近相交的几条短线。
        func continuous(_ p: Int, _ start: Int, _ end: Int, _ edge: (Int, Int) -> Bool) -> Bool {
            var hits = 0
            for i in 0..<16 where edge(p, start + (end - start) * (2 * i + 1) / 32) {
                hits += 1
            }
            return hits >= 12
        }
        let left = lines(x, -1, width, y, height, vertical)
        let right = lines(x, 1, width, y, height, vertical)
        let top = lines(y, -1, height, x, width, horizontal)
        let bottom = lines(y, 1, height, x, width, horizontal)
        var best: CGRect?
        var bestArea = width * height
        for l in left {
            for r in right where r - l >= 36 {
                for t in top where t == 0 || continuous(t, l, r, horizontal) {
                    for b in bottom where b - t >= 24 {
                        let area = (r - l) * (b - t)
                        // 允许一边贴着屏幕，比如从屏幕顶端降下来的终端。
                        let touching = (l == 0 ? 1 : 0) + (r == width ? 1 : 0)
                            + (t == 0 ? 1 : 0) + (b == height ? 1 : 0)
                        guard area < bestArea, touching <= 1,
                              b == height || continuous(b, l, r, horizontal),
                              l == 0 || continuous(l, t, b, vertical),
                              r == width || continuous(r, t, b, vertical) else { continue }
                        best = CGRect(x: l, y: height - b, width: r - l, height: b - t)
                        bestArea = area
                    }
                }
            }
        }
        return best
    }
}
