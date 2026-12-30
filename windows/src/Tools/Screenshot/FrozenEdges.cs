using System;
using System.Collections.Generic;

namespace Toolbox
{
    /// 在定格的画面里找包住某一点的清晰矩形，例如网页里的浮层、图片。它们没有自己的窗口，只能靠边线认。
    public static class FrozenEdges
    {
        /// 坐标相对这块显示器左上角。找不到时返回 null。
        /// 高缩放比例的屏幕按"点"来找（和 100% 缩放时一样快），最后再把每条边精确到像素。
        public static unsafe RECT? Find(int* pixels, int pixelWidth, int pixelHeight, double scale, int px, int py)
        {
            int width = (int)(pixelWidth / scale), height = (int)(pixelHeight / scale);
            if (width < 8 || height < 8) return null;
            var xs = new int[width];
            for (int i = 0; i < width; i++) xs[i] = Math.Min((int)(i * scale), pixelWidth - 1);
            var rows = new int[height];
            for (int i = 0; i < height; i++) rows[i] = Math.Min((int)(i * scale), pixelHeight - 1);
            px = Math.Max(0, Math.Min(px, pixelWidth - 1));
            py = Math.Max(0, Math.Min(py, pixelHeight - 1));
            int x = Math.Min((int)(px / scale), width - 1), y = Math.Min((int)(py / scale), height - 1);
            // 鼠标这一格就取鼠标所在的那个像素。取格子的左上角的话，紧挨着边时会落到边的另一侧，认成外面那块。
            xs[x] = px;
            rows[y] = py;

            int Difference(int a, int b) =>
                Math.Abs((a & 255) - (b & 255)) + Math.Abs((a >> 8 & 255) - (b >> 8 & 255)) + Math.Abs((a >> 16 & 255) - (b >> 16 & 255));
            int At(int cx, int cy) => pixels[rows[cy] * pixelWidth + xs[cx]];
            bool Vertical(int cx, int cy) => Difference(At(cx - 1, cy), At(cx, cy)) >= 36;
            bool Horizontal(int cy, int cx) => Difference(At(cx, cy - 1), At(cx, cy)) >= 36;

            // 沿十字线向四周找连续的直边。跳过文字笔画和噪点，每个方向最多取四条，再加上屏幕边缘。
            List<int> Lines(int start, int direction, int limit, int across, int length, Func<int, int, bool> edge)
            {
                var found = new List<int>(5);
                int p = direction > 0 ? start + 1 : start;
                while (p > 0 && p < limit && found.Count < 4)
                {
                    if (edge(p, across))
                    {
                        // 两边连起来至少延伸 18 个点。靠近角落时，单侧够长也算。
                        int run = 1;
                        for (int step = -2; step <= 2; step += 4)
                            for (int a = across + step; run < 10 && a >= 0 && a < length && edge(p, a); a += step) run++;
                        if (run >= 10) { found.Add(p); p += 2 * direction; }
                    }
                    p += direction;
                }
                found.Add(direction > 0 ? limit : 0);
                return found;
            }

            // 再沿每条边验证全长，排除恰好在鼠标附近相交的几条短线。
            bool Continuous(int p, int start, int end, Func<int, int, bool> edge)
            {
                int hits = 0;
                for (int i = 0; i < 16; i++) if (edge(p, start + (end - start) * (2 * i + 1) / 32)) hits++;
                return hits >= 12;
            }

            var left = Lines(x, -1, width, y, height, Vertical);
            var right = Lines(x, 1, width, y, height, Vertical);
            var top = Lines(y, -1, height, x, width, Horizontal);
            var bottom = Lines(y, 1, height, x, width, Horizontal);
            RECT? best = null;
            long bestArea = (long)width * height;
            foreach (int l in left)
                foreach (int r in right)
                {
                    if (r - l < 36) continue;
                    foreach (int t in top)
                    {
                        if (t != 0 && !Continuous(t, l, r, Horizontal)) continue;
                        foreach (int b in bottom)
                        {
                            if (b - t < 24) continue;
                            long area = (long)(r - l) * (b - t);
                            // 允许一边贴着屏幕，例如从屏幕顶端降下来的窗口。
                            int touching = (l == 0 ? 1 : 0) + (r == width ? 1 : 0) + (t == 0 ? 1 : 0) + (b == height ? 1 : 0);
                            if (area >= bestArea || touching > 1) continue;
                            if (b != height && !Continuous(b, l, r, Horizontal)) continue;
                            if (l != 0 && !Continuous(l, t, b, Vertical)) continue;
                            if (r != width && !Continuous(r, t, b, Vertical)) continue;
                            best = new RECT(l, t, r, b);
                            bestArea = area;
                        }
                    }
                }
            if (best == null) return null;

            // 精确到像素：边落在两个采样点之间，逐个像素比较，取差别最大的那一处。
            var f = best.Value;
            int Refine(int p, int limit, int pixelLimit, int[] map, int start, int end, int[] otherMap, bool isVertical)
            {
                if (p == 0) return 0;
                if (p >= limit) return pixelLimit;
                int bestAt = map[p], bestSum = -1;
                for (int q = map[p - 1] + 1; q <= map[p]; q++)
                {
                    int sum = 0;
                    for (int i = 0; i < 16; i++)
                    {
                        int o = otherMap[start + (end - start) * (2 * i + 1) / 32];
                        sum += isVertical ? Difference(pixels[o * pixelWidth + q - 1], pixels[o * pixelWidth + q])
                                          : Difference(pixels[(q - 1) * pixelWidth + o], pixels[q * pixelWidth + o]);
                    }
                    if (sum > bestSum) { bestSum = sum; bestAt = q; }
                }
                return bestAt;
            }
            return new RECT(
                Refine(f.Left, width, pixelWidth, xs, f.Top, f.Bottom, rows, true), Refine(f.Top, height, pixelHeight, rows, f.Left, f.Right, xs, false),
                Refine(f.Right, width, pixelWidth, xs, f.Top, f.Bottom, rows, true), Refine(f.Bottom, height, pixelHeight, rows, f.Left, f.Right, xs, false));
        }
    }
}
