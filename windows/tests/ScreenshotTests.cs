using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Toolbox.Tests
{
    public static class ScreenshotTextTests
    {
        private static readonly string[] sample =
        {
            "请在设置里打开“自动更新”，然后重新启动电脑。",
            "Open the settings page and press Ctrl + Shift + S to save.",
            "接口返回 404 错误：user_id 不能为空，请检查参数。",
            "会议时间：2026 年 12 月 29 日 14:30，地点在三楼会议室",
            "Windows 11 版本的 Penknife 支持截图、贴图和窗口管理",
        };

        private static Shot Draw(double size, double scale)
        {
            Theme.Load();
            var text = new TextBlock { Text = string.Join("\n", sample), FontSize = size, FontFamily = Theme.Font, LineHeight = size * 1.7, Foreground = Brushes.Black };
            var host = new Border { Background = Brushes.White, Padding = new Thickness(12), Child = text };
            TextOptions.SetTextFormattingMode(host, TextFormattingMode.Display);
            host.Measure(new Size(2000, 2000));
            host.Arrange(new Rect(host.DesiredSize));
            var r = new RenderTargetBitmap((int)(host.ActualWidth * scale), (int)(host.ActualHeight * scale), 96 * scale, 96 * scale, PixelFormats.Pbgra32);
            r.Render(host);
            r.Freeze();
            return new Shot(r, new RECT(0, 0, r.PixelWidth, r.PixelHeight), scale);
        }

        private static int Distance(string a, string b)
        {
            var row = Enumerable.Range(0, b.Length + 1).ToArray();
            for (int i = 1; i <= a.Length; i++)
            {
                int diagonal = row[0];
                row[0] = i;
                for (int j = 1; j <= b.Length; j++)
                {
                    int next = Math.Min(Math.Min(row[j], row[j - 1]) + 1, diagonal + (a[i - 1] == b[j - 1] ? 0 : 1));
                    diagonal = row[j];
                    row[j] = next;
                }
            }
            return row[b.Length];
        }

        private static string Plain(string s) => new string(s.Where(c => !char.IsWhiteSpace(c)).ToArray());

        /// 用系统引擎认一段 WPF 画的字。识别率随系统版本会有出入，只卡一个下限。
        public static void 默认放大倍数的识别率()
        {
            var truth = Plain(string.Concat(sample));
            double Rate(double size, double scale, double target) =>
                100.0 * (1 - (double)Distance(truth, Plain(Check.Wait(TextRecognizer.Recognize(Draw(size, scale), target), 30000))) / truth.Length);
            foreach (var target in new[] { 1, 1.5, 2, 2.5, 3 })
            {
                var rates = new[] { 12.0, 13, 14, 15, 16 }.Select(z => Rate(z, 1, target)).ToArray();
                Harness.Print($"      100% 缩放，放大 {target} 倍：" + string.Join("  ", rates.Select(r => r.ToString("F1"))) + $"  平均 {rates.Average():F1}");
                if (target == 2) Check.That(rates.Average() > 80, "平均识别率过低");
            }
        }

        public static void 很小的图和空白图不出错()
        {
            foreach (var side in new[] { 1, 3, 20, 60 })
                Check.Equal("", Check.Wait(TextRecognizer.Recognize(ScreenshotSamples.Solid(side, side, 0xFFFFFF, 1))), side + " 像素");
        }

        public static void 汉字之间不留空格()
        {
            Check.Equal("你好，世界Hello World 2.0版，“好”", TextRecognizer.Join(new[] { "你", "好", "，", "世", "界", "Hello", "World", "2.0", "版", "，", "“", "好", "”" }));
            Check.Equal("窗口", TextRecognizer.Join(new[] { "窗", "囗" }));
            Check.Equal("", TextRecognizer.Join(new string[0]));
        }
    }

    /// 造图用的小工具。
    public static class ScreenshotSamples
    {
        public static Shot Make(int w, int h, Func<int, int, int> color, double scale)
        {
            var pixels = new int[w * h];
            for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) pixels[y * w + x] = color(x, y);
            return new Shot(BitmapSource.Create(w, h, 96, 96, PixelFormats.Bgr32, null, pixels, w * 4), new RECT(100, 50, 100 + w, 50 + h), scale);
        }

        public static Shot Solid(int w, int h, int color, double scale) => Make(w, h, (x, y) => color, scale);
        /// 每个像素颜色都不同，错一个像素就能看出来。
        public static Shot Noise(int w, int h, double scale) => Make(w, h, (x, y) => (x * 7919 ^ y * 104729) * 2654435 & 0xFFFFFF, scale);

        public static int[] Pixels(BitmapSource image)
        {
            var data = Images.ToBgra(image);
            var result = new int[data.Length / 4];
            for (int i = 0; i < result.Length; i++) result[i] = data[i * 4] | data[i * 4 + 1] << 8 | data[i * 4 + 2] << 16;
            return result;
        }

        public static unsafe FrozenScreen Screen(int w, int h, double scale, Func<int, int, int> color, int left = 0, int top = 0)
        {
            var bounds = new RECT(left, top, left + w, top + h);
            var screen = new FrozenScreen(new Display { Bounds = bounds, Work = bounds, Scale = scale });
            var p = (int*)screen.Bits;
            for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) p[y * w + x] = color(x, y);
            return screen;
        }

        public static void Save(BitmapSource image, string name) => File.WriteAllBytes(Path.Combine(Harness.OutputDirectory, name + ".png"), Images.ToPng(image));
    }

    public static class ScreenshotEdgesTests
    {
        private static unsafe RECT? Find(FrozenScreen s, int x, int y) => FrozenEdges.Find((int*)s.Bits, s.Width, s.Height, s.Display.Scale, x, y);

        public static void 边界精确到像素()
        {
            foreach (var scale in new[] { 1.0, 1.25, 1.5, 1.75, 2.0, 3.0 })
                foreach (var offset in new[] { 0, 1, 2, 3 })
                {
                    int w = (int)(600 * scale), h = (int)(400 * scale);
                    var box = new RECT((int)(100 * scale) + offset, (int)(80 * scale) + offset, (int)(400 * scale) + offset, (int)(300 * scale) + offset);
                    using (var s = ScreenshotSamples.Screen(w, h, scale, (x, y) => box.Contains(x, y) ? 0xFFFFFF : 0x505560))
                    {
                        var found = Find(s, box.Left + box.Width / 2, box.Top + box.Height / 2);
                        Check.Equal(box.ToString(), found?.ToString(), $"缩放 {scale} 偏移 {offset}");
                    }
                }
        }

        /// 从紧挨着边的位置去指，也要找到自己所在的这一块。
        public static void 贴着边指也认得出()
        {
            foreach (var scale in new[] { 1.0, 1.5, 2.0 })
            {
                var box = new RECT((int)(101 * scale), (int)(81 * scale), (int)(401 * scale), (int)(301 * scale));
                using (var s = ScreenshotSamples.Screen((int)(600 * scale), (int)(400 * scale), scale, (x, y) => box.Contains(x, y) ? 0xFFFFFF : 0x505560))
                    foreach (var p in new[] { new POINT(box.Left, box.Top + 60), new POINT(box.Right - 1, box.Top + 60), new POINT(box.Left + 60, box.Top), new POINT(box.Left + 60, box.Bottom - 1) })
                        Check.Equal(box.ToString(), Find(s, p.X, p.Y)?.ToString(), $"缩放 {scale} 点 {p.X},{p.Y}");
            }
        }

        public static void 嵌套取里层_文字不误认_纯色找不到()
        {
            var outer = new RECT(50, 40, 550, 360);
            var inner = new RECT(120, 100, 320, 220);
            var random = new Random(1);
            using (var s = ScreenshotSamples.Screen(600, 400, 1, (x, y) =>
                inner.Contains(x, y) ? (y / 6 % 3 == 0 && random.Next(3) == 0 && x > 130 && x < 300 ? 0x202020 : 0xFFFFFF) : outer.Contains(x, y) ? 0xC0D0F0 : 0x303030))
            {
                Check.Equal(inner.ToString(), Find(s, 200, 150)?.ToString(), "里层");
                Check.Equal(outer.ToString(), Find(s, 450, 300)?.ToString(), "外层");
            }
            using (var s = ScreenshotSamples.Screen(600, 400, 1, (x, y) => 0x808080)) Check.Equal(null, Find(s, 300, 200), "纯色");
        }
    }

    public static class ScreenshotLayoutTests
    {
        public static void 候选范围从小到大()
        {
            var screen = new RECT(1920, 0, 3840, 1080);
            var window = new RECT(2000, 100, 3000, 900);
            var button = new RECT(2100, 200, 2200, 240);
            var panel = new RECT(2050, 150, 2600, 700);
            var got = SelectionLayout.Candidates(new[] { panel, button, new RECT(2110, 210, 2115, 215) }, new RECT(2051, 151, 2601, 701), window, screen, 16);
            Check.Equal(string.Join(" ", new[] { button.Offset(-1920, 0), panel.Offset(-1920, 0), window.Offset(-1920, 0), new RECT(0, 0, 1920, 1080) }), string.Join(" ", got));
        }

        public static void 画面里的矩形和几乎一样大的合并()
        {
            var screen = new RECT(0, 0, 1000, 800);
            var got = SelectionLayout.Candidates(new RECT[0], new RECT(101, 101, 499, 499), new RECT(100, 100, 500, 500), screen, 16);
            Check.Equal(2, got.Count);
            Check.Equal("(100,100) 400×400", got[0].ToString(), "留外面那个");
            // 跨出屏幕的窗口裁到屏幕内；没有窗口时只有整块屏幕。
            Check.Equal("(0,0) 300×200", SelectionLayout.Candidates(new RECT[0], null, new RECT(-50, -50, 300, 200), screen, 16)[0].ToString());
            Check.Equal(1, SelectionLayout.Candidates(new RECT[0], null, null, screen, 16).Count);
            Check.Equal(1, SelectionLayout.Candidates(new RECT[0], null, screen, screen, 16).Count, "窗口铺满整屏");
        }
    }

    public static class ScreenshotSelectionTests
    {
        private const int W = 1200, H = 800;
        private static readonly RECT box = new RECT(300, 200, 900, 600);
        private static int Color(int x, int y) => box.Contains(x, y) ? 0xF4F4F8 : 0x3A5A78;

        /// 正式运行时一切都在界面线程的消息循环里，异步的后半段会回到界面线程。测试里没有消息循环，要自己接上。
        static ScreenshotSelectionTests() =>
            System.Threading.SynchronizationContext.SetSynchronizationContext(new System.Windows.Threading.DispatcherSynchronizationContext());

        private static IntPtr At(int x, int y) => new IntPtr(y << 16 | x);

        public static void 移动_拖动_画出来的样子()
        {
            var layout = new SelectionLayout(new List<SelectionLayout.WindowInfo>());
            using (var view = new SelectionView(ScreenshotSamples.Screen(W, H, 1.5, Color), layout, false))
            {
                RECT? finished = null;
                view.OnFinish = r => finished = r;
                view.MoveMouse(500, 400);
                ScreenshotSamples.Save(view.Snapshot(), "框选-自动");
                var p = ScreenshotSamples.Pixels(view.Snapshot());
                int Get(int x, int y) => p[y * W + x];
                Check.Equal(0x007AFF, Get(300, 300), "左边框");
                Check.Equal(0x007AFF, Get(899, 300), "右边框");
                Check.Equal(0xF4F4F8, Get(700, 300), "框内原样");
                Check.That(Get(100, 700) != 0x3A5A78 && (Get(100, 700) & 255) < 0x60, "框外压暗");

                Native.SendMessage(view.Handle, Native.WM_LBUTTONDOWN, new IntPtr(1), At(400, 300));
                Native.SendMessage(view.Handle, Native.WM_MOUSEMOVE, new IntPtr(1), At(1000, 700));
                Native.SendMessage(view.Handle, Native.WM_MOUSEMOVE, new IntPtr(1), At(350, 100));
                Check.That(view.IsDragging, "在拖动");
                var dragged = view.Snapshot();
                ScreenshotSamples.Save(dragged, "框选-拖动");
                p = ScreenshotSamples.Pixels(dragged);
                Check.Equal(0xFFFFFF, Get(350, 200), "白边框");
                Check.Equal(0x3A5A78, Get(380, 250 - 100), "往回拖之后，新选区里没有残留");
                Check.That(Get(700, 500) != 0xF4F4F8, "拖过又离开的地方重新压暗");
                Native.SendMessage(view.Handle, Native.WM_LBUTTONUP, IntPtr.Zero, At(350, 100));
                Check.Equal("(350,100) 50×200", finished?.ToString(), "松手得到的范围");
            }
        }

        /// 随便动一通之后，画布必须和"一次画到位"的结果一模一样，局部重画才算没有漏。
        public static void 局部重画没有残留()
        {
            var layout = new SelectionLayout(new List<SelectionLayout.WindowInfo> { new SelectionLayout.WindowInfo { Rect = new RECT(50, 50, 1100, 750), Elements = new ElementTree(IntPtr.Zero, new RECT()) } });
            using (var moved = new SelectionView(ScreenshotSamples.Screen(W, H, 1.5, Color), layout, false))
            using (var direct = new SelectionView(ScreenshotSamples.Screen(W, H, 1.5, Color), layout, false))
            {
                var random = new Random(3);
                for (int i = 0; i < 200; i++) moved.MoveMouse(random.Next(W), random.Next(H), true);
                foreach (var p in new[] { new POINT(1190, 790), new POINT(10, 10), new POINT(500, 300) })
                {
                    moved.MoveMouse(p.X, p.Y, true);
                    direct.MoveMouse(p.X, p.Y, true);
                }
                var a = ScreenshotSamples.Pixels(moved.Snapshot());
                var b = ScreenshotSamples.Pixels(direct.Snapshot());
                int different = Enumerable.Range(0, a.Length).Count(i => a[i] != b[i]);
                if (different > 0)
                {
                    ScreenshotSamples.Save(moved.Snapshot(), "残留-动过");
                    ScreenshotSamples.Save(direct.Snapshot(), "残留-直接");
                }
                Check.Equal(0, different, "不一样的像素数");
            }
        }

        public static void 滚轮换层级_点一下选中()
        {
            var layout = new SelectionLayout(new List<SelectionLayout.WindowInfo> { new SelectionLayout.WindowInfo { Rect = new RECT(50, 50, 1100, 750), Elements = new ElementTree(IntPtr.Zero, new RECT()) } });
            using (var view = new SelectionView(ScreenshotSamples.Screen(W, H, 1.5, Color), layout, false))
            {
                RECT? finished = null;
                view.OnFinish = r => finished = r;
                view.MoveMouse(500, 400);
                foreach (var expected in new[] { box, new RECT(50, 50, 1100, 750), new RECT(0, 0, W, H), new RECT(0, 0, W, H) })
                {
                    Native.SendMessage(view.Handle, Native.WM_LBUTTONDOWN, new IntPtr(1), At(500, 400));
                    Native.SendMessage(view.Handle, Native.WM_LBUTTONUP, IntPtr.Zero, At(500, 400));
                    Check.Equal(expected.ToString(), finished?.ToString());
                    Native.SendMessage(view.Handle, Native.WM_MOUSEWHEEL, new IntPtr(120 << 16), At(500, 400));
                }
                bool cancelled = false;
                view.OnFinish = r => cancelled = r == null;
                Native.SendMessage(view.Handle, Native.WM_RBUTTONUP, IntPtr.Zero, At(5, 5));
                Check.That(cancelled, "右键取消");
            }
        }

        /// 只量画到内存画布的时间，窗口没有显示，不含系统把它送上屏幕的部分。
        public static void 重画耗时_4K()
        {
            const int w = 3840, h = 2160;
            var layout = new SelectionLayout(new List<SelectionLayout.WindowInfo>());
            var inner = new RECT(800, 500, 2600, 1700);
            var random = new Random(5);
            foreach (var scale in new[] { 1.0, 2.0 })
                using (var view = new SelectionView(ScreenshotSamples.Screen(w, h, scale, (x, y) => inner.Contains(x, y) ? 0xFFFFFF : 0x405060 + (x / 97 + y / 61) % 7), layout, false))
                {
                    view.MoveMouse(1000, 800);
                    double Time(bool detect, int n)
                    {
                        var watch = Stopwatch.StartNew();
                        for (int i = 0; i < n; i++) view.MoveMouse(1000 + i * 5 % 1400, 800 + i * 3 % 700, detect);
                        Native.GdiFlush();
                        return watch.Elapsed.TotalMilliseconds / n;
                    }
                    double plain = Time(false, 500), full = Time(true, 200);
                    Native.SendMessage(view.Handle, Native.WM_LBUTTONDOWN, new IntPtr(1), At(100, 100));
                    double drag = Time(false, 500);
                    Harness.Print($"      缩放 {scale}：移动 {plain:F3}ms，每次都重新找边界 {full:F3}ms，拖动 {drag:F3}ms");
                    Check.That(plain < 8 && full < 16 && drag < 8, "太慢");
                }
        }

        public static void 裁图和取色()
        {
            using (var s = ScreenshotSamples.Screen(W, H, 1.5, (x, y) => y * W + x, -1200, 30))
            {
                var shot = s.Crop(new RECT(10, 20, 13, 22));
                Check.Equal("(-1190,50) 3×2", shot.Rect.ToString());
                Check.Equal(string.Join(",", new[] { 24010, 24011, 24012, 25210, 25211, 25212 }), string.Join(",", ScreenshotSamples.Pixels(shot.Image)));
                Check.Equal(W * H - 1, s.Color(99999, 99999), "超出范围取边上的");
                Check.That(s.Crop(new RECT(-20, -20, -5, -5)) == null, "全在外面");
            }
        }
    }

    public static class ScreenshotAnnotationTests
    {
        private static Annotation Make(AnnotationTool tool, double x1, double y1, double x2, double y2) => new Annotation(tool, new Point(x1, y1), new Point(x2, y2), Colors.Red, 4);

        public static void 抓住标注的范围()
        {
            var r = Make(AnnotationTool.Rectangle, 200, 150, 100, 50);
            Check.That(r.IsGrabbed(new Point(97, 100), 6, false) && r.IsGrabbed(new Point(107, 100), 6, false), "边线附近");
            Check.That(!r.IsGrabbed(new Point(150, 100), 6, true) && !r.IsGrabbed(new Point(90, 100), 6, true), "框里和远处");
            Check.That(Make(AnnotationTool.Rectangle, 0, 0, 10, 10).IsGrabbed(new Point(5, 5), 6, false), "小框整块都算");
            var a = Make(AnnotationTool.Arrow, 0, 0, 100, 0);
            Check.That(a.IsGrabbed(new Point(50, 8), 6, false) && !a.IsGrabbed(new Point(50, 9), 6, false) && !a.IsGrabbed(new Point(110, 0), 6, false), "箭头");
            var m = Make(AnnotationTool.Mosaic, 0, 0, 50, 50);
            Check.That(m.IsGrabbed(new Point(25, 25), 6, true) && !m.IsGrabbed(new Point(25, 25), 6, false), "打码块只在标注时抓");
        }

        public static void 合成只改标注的地方()
        {
            var shot = ScreenshotSamples.Noise(400, 300, 1.5);
            var renderer = new AnnotationRenderer(shot);
            Check.That(ReferenceEquals(shot, renderer.Flatten(new Annotation[0])), "没有标注就是原图");
            var result = renderer.Flatten(new[] { Make(AnnotationTool.Mosaic, 33.4, 22.6, 121.2, 97.1), Make(AnnotationTool.Rectangle, 200, 150, 350, 250), Make(AnnotationTool.Arrow, 20, 280, 150, 200) });
            Check.Equal(PixelFormats.Bgr32, result.Image.Format);
            Check.That(result.Image.IsFrozen && result.Scale == 1.5 && result.Rect.Same(shot.Rect), "位置和缩放保留");
            var before = ScreenshotSamples.Pixels(shot.Image);
            var after = ScreenshotSamples.Pixels(result.Image);
            for (int y = 0; y < 300; y++)
                for (int x = 0; x < 400; x++)
                {
                    int i = y * 400 + x;
                    bool mosaic = x >= 33 && x < 122 && y >= 22 && y < 98;
                    if (mosaic)
                    {
                        // 每一格 15 个像素见方，颜色一致，并且是原图那一格的平均。
                        int bx = Math.Max(33, x / 15 * 15), by = Math.Max(22, y / 15 * 15);
                        Check.Equal(after[by * 400 + bx], after[i], $"色块 {x},{y}");
                    }
                    else if (x >= 160 && y < 140 || x > 210 && x < 340 && y > 160 && y < 240) Check.Equal(before[i], after[i], $"没标注的地方 {x},{y}");
                }
            long sum = 0;
            for (int y = 45; y < 60; y++) for (int x = 60; x < 75; x++) sum += before[y * 400 + x] & 255;
            Check.Equal((int)(sum / 225), after[50 * 400 + 65] & 255, "平均色");
            Check.Equal(0xFF0000, after[150 * 400 + 270], "方框的线");
            Check.Equal(0xFF0000, after[200 * 400 + 270 - 70], "方框左边");
            ScreenshotSamples.Save(new AnnotationRenderer(ScreenshotSamples.Solid(400, 300, 0xEEEEEE, 1)).Flatten(new[] { Make(AnnotationTool.Rectangle, 200, 150, 350, 250), Make(AnnotationTool.Arrow, 20, 280, 150, 200), Make(AnnotationTool.Arrow, 380, 20, 372, 24) }).Image, "标注");
        }

        /// 界面里的一块内容按某个缩放比例画出来，返回像素。
        private static BitmapSource Draw(PinnedView view, int w, int h, double scale)
        {
            VisualTreeHelper.SetRootDpi(view, new DpiScale(scale, scale));
            var size = new Size(w / scale, h / scale);
            view.Measure(size);
            view.Arrange(new Rect(size));
            var r = new RenderTargetBitmap(w, h, 96 * scale, 96 * scale, PixelFormats.Pbgra32);
            r.Render(view);
            return r;
        }

        public static void 贴图原大小时和截图逐像素一致()
        {
            foreach (var scale in new[] { 1.0, 1.25, 1.5, 1.75, 2.0 })
                foreach (var size in new[] { 201, 334, 777 })
                {
                    var shot = ScreenshotSamples.Noise(size, 137, scale);
                    var got = ScreenshotSamples.Pixels(Draw(new PinnedView(shot), size, 137, scale));
                    var want = ScreenshotSamples.Pixels(shot.Image);
                    for (int y = 1; y < 136; y++) for (int x = 1; x < size - 1; x++) Check.Equal(want[y * size + x], got[y * size + x], $"缩放 {scale} 宽 {size} 点 {x},{y}");
                }
        }

        public static void 画_挪_撤销()
        {
            AnnotationStyles.Set(4, 2);
            var shot = ScreenshotSamples.Solid(300, 200, 0xFFFFFF, 2);
            var view = new PinnedView(shot);
            Draw(view, 300, 200, 2);
            Check.That(!view.Press(new Point(50, 50), 1), "没在标注时，拖动是移动整张图");
            view.State.Toggle(AnnotationTool.Rectangle);
            Check.That(view.Press(new Point(20, 20), 1), "开始画");
            view.Drag(new Point(100, 80));
            view.Release();
            Check.Equal(1, view.State.Count);
            // 界面单位乘 2 才是图片像素。
            Check.Equal(0x007AFF, ScreenshotSamples.Pixels(view.Rendered().Image)[100 * 300 + 40], "左边线");
            // 点一下没动，不算画了一处。
            view.Press(new Point(60, 50), 1);
            view.Release();
            Check.Equal(1, view.State.Count);
            view.State.Tool = null;
            Check.That(view.Press(new Point(20, 50), 1), "按住边线是挪它");
            view.Drag(new Point(30, 50));
            view.Release();
            var p = ScreenshotSamples.Pixels(view.Rendered().Image);
            Check.That(p[100 * 300 + 60] == 0x007AFF && p[100 * 300 + 40] == 0xFFFFFF, "挪了 10 个单位");
            view.Undo();
            Check.That(view.State.Count == 0 && ReferenceEquals(shot, view.Rendered()), "撤销后回到原图");
            AnnotationStyles.Set(0, 1);
        }

        public static void 缩放范围和中心()
        {
            var now = new RECT(100, 100, 300, 200);
            Check.Equal("(0,50) 400×200", PinnedImage.Zoomed(now, 200, 100, 2).ToString());
            double z = 1;
            for (int i = 0; i < 40; i++) z = PinnedImage.NextZoom(z, 1);
            Check.Equal(5.0, z);
            for (int i = 0; i < 80; i++) z = PinnedImage.NextZoom(z, -1);
            Check.Equal(0.2, z);
            Check.Equal(1.0, PinnedImage.NextZoom(PinnedImage.NextZoom(1, 3), -3), "来回滚回到原样");
        }
    }

    public static class ScreenshotPanelTests
    {
        private static Shot Picture() => ScreenshotSamples.Make(900, 500, (x, y) => (x / 60 + y / 60) % 2 == 0 ? 0xDDE6F5 : 0x5A7FB8, 1.5);

        public static void 按钮条的位置()
        {
            var area = new RECT(0, 0, 1920, 1040);
            var size = new Native.SIZE(500, 40);
            string At(RECT r) { var p = CaptureBar.Position(r, size, area, 8); return p.X + "," + p.Y; }
            Check.Equal("500,608", At(new RECT(300, 200, 1000, 600)), "下面，右对齐");
            Check.Equal("500,552", At(new RECT(300, 600, 1000, 1030)), "上面");
            Check.Equal("1412,992", At(new RECT(0, 0, 1920, 1040)), "图内右下角");
            Check.Equal("1412,1000", At(new RECT(0, 0, 1920, 1080)), "整屏时不压在任务栏下面");
            Check.Equal("8,108", At(new RECT(10, 50, 100, 100)), "不超出左边");
        }

        public static void 按键()
        {
            var state = new AnnotationState();
            var got = new List<string>();
            bool Press(Key k) => CaptureBar.HandleKey(k, state, a => got.Add(a.ToString()), () => got.Add("Undo"));
            foreach (var k in new[] { Key.C, Key.T, Key.S, Key.O, Key.Q, Key.Z }) Check.That(Press(k), k.ToString());
            Press(Key.R);
            Check.Equal(AnnotationTool.Rectangle, state.Tool);
            Press(Key.Escape);
            Check.Equal(null, state.Tool, "Esc 先退出标注");
            Press(Key.Escape);
            Check.That(!Press(Key.B), "别的键不管");
            Check.Equal("Copy Pin Save ExtractText AskAI Undo Cancel", string.Join(" ", got));
        }

        private static FrameworkElement Boxed(FrameworkElement content)
        {
            var b = new Border { Child = content, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            b.SetResourceReference(Border.BackgroundProperty, "Popup");
            return b;
        }

        public static void 外观_按钮条()
        {
            Check.Render(() => Boxed(CaptureBar.Build(new AnnotationState(), a => { }, () => { })), "按钮条", 660, 60);
            var state = new AnnotationState { Count = 1, Tool = AnnotationTool.Arrow };
            Check.Render(() => Boxed(CaptureBar.Build(state, a => { }, () => { })), "按钮条-标注中", 660, 60);
        }

        public static void 外观_提问窗口()
        {
            var shot = Picture();
            Check.Render(() => Boxed(AskAIPanel.Build(shot, AICommand.Presets(), true, (a, b) => { }, () => { })), "提问", 420, 300);
            var many = AICommand.Presets().Concat(new[] { new AICommand { Name = "看看这个界面哪里不好用" }, new AICommand { Name = "写成待办" } });
            Check.Render(() => Boxed(AskAIPanel.Build(ScreenshotSamples.Solid(30, 12, 0x3366CC, 1), many, false, (a, b) => { }, () => { })), "提问-没配置", 420, 340);
        }

        public static void 外观_右键菜单()
        {
            var pin = new PinnedImage(Picture());
            pin.State.Tool = AnnotationTool.Rectangle;
            pin.State.Count = 1;
            // 菜单不能直接放进别的界面里，取出每一项摆成一列看。
            Check.Render(() => { var m = new Menu(); m.ItemsPanel = new ItemsPanelTemplate(new FrameworkElementFactory(typeof(StackPanel))); m.SetResourceReference(Control.BackgroundProperty, "Popup"); foreach (var i in pin.MenuItems()) m.Items.Add(i); return m; }, "贴图菜单", 220, 560);
            Check.Render(() => { var m = new Menu(); m.ItemsPanel = new ItemsPanelTemplate(new FrameworkElementFactory(typeof(StackPanel))); m.SetResourceReference(Control.BackgroundProperty, "Popup"); foreach (var i in AnnotationStyles.ColorItems().Concat(AnnotationStyles.WidthItems())) m.Items.Add(i); return m; }, "颜色粗细菜单", 200, 380);
        }

        public static void 设置页()
        {
            using (var tool = new ScreenshotTool())
            {
                Check.Render(tool.CreatePage, "截图设置页", 760, 700);
                Check.Equal(1, tool.TrayItems().Count());
                AnnotationStyles.Set(3, 2);
                var saved = SettingsFile.Load("screenshot.json").Dict();
                Check.That(saved.Int("color") == 3 && saved.Int("width") == 2, "选过就存下来");
                AnnotationStyles.Set(0, 1);
            }
        }

        /// 窗口建好摆到位，但不显示。
        public static void 贴图窗口和截图一样大()
        {
            foreach (var display in Displays.All())
            {
                var shot = ScreenshotSamples.Solid(333, 77, 0xFFFFFF, display.Scale);
                var rect = new RECT(display.Bounds.Left + 51, display.Bounds.Top + 33, display.Bounds.Left + 51 + 333, display.Bounds.Top + 33 + 77);
                var pin = new PinnedImage(new Shot(shot.Image, rect, display.Scale));
                pin.PrepareInPlace();
                Check.Equal(rect.ToString(), pin.PixelBounds.ToString(), "缩放 " + display.Scale);
                Check.That(!Native.IsWindowVisible(pin.Handle), "没有显示出来");
                pin.Close();
            }
        }

        /// 只读屏幕和窗口列表，不显示任何东西。没有显示器的会话里跳过。
        public static void 真实桌面上抓屏和列窗口()
        {
            var displays = Displays.All();
            if (displays.Count == 0) return;
            var watch = Stopwatch.StartNew();
            var layout = SelectionLayout.Capture();
            double list = watch.Elapsed.TotalMilliseconds;
            int elements = 0;
            foreach (var w in layout.Windows.Take(5))
            {
                var found = Check.Wait(w.Elements.Query((w.Rect.Left + w.Rect.Right) / 2, (w.Rect.Top + w.Rect.Bottom) / 2));
                elements += found.Count;
                for (int i = 1; i < found.Count; i++) Check.That(found[i].Area >= found[i - 1].Area, "从里到外");
            }
            Harness.Print($"      {layout.Windows.Count} 个窗口 {list:F1}ms，前 5 个窗口正中共 {elements} 级控件");
            watch.Restart();
            try
            {
                var screens = FrozenScreen.CaptureAll();
                Harness.Print($"      抓 {screens.Count} 块显示器 {watch.Elapsed.TotalMilliseconds:F1}ms");
                Check.Equal(displays.Count, screens.Count);
                screens.ForEach(x => x.Dispose());
            }
            catch (System.ComponentModel.Win32Exception e) { Harness.Print("      这个会话现在不能抓屏：" + e.Message); }
        }

        public static void 保存文件的命名()
        {
            var directory = Path.Combine(SettingsFile.Directory, "截图");
            var time = new DateTime(2026, 12, 9, 8, 5, 3);
            var flat = ScreenshotSamples.Solid(200, 100, 0x123456, 1);
            Check.Equal("截图 2026-12-09 08.05.03.png", Path.GetFileName(ScreenshotTool.Write(flat, directory, time)));
            Check.Equal("截图 2026-12-09 08.05.03-2.png", Path.GetFileName(ScreenshotTool.Write(flat, directory, time)));
            var photo = ScreenshotSamples.Make(400, 300, (x, y) => ((int)(127 + 100 * Math.Sin(x / 31.0) + (x * 31 + y * 17) % 9) & 255) << 16 | ((x + y) / 4 + (x * 13 ^ y * 7) % 7 & 255) << 8 | (y * 255 / 300), 1);
            Check.Equal(".jpg", Path.GetExtension(ScreenshotTool.Write(photo, directory, time)), "渐变加噪点的图");
        }

        public static void 复制用的格式()
        {
            var shot = ScreenshotSamples.Noise(5, 3, 1);
            var flat = new AnnotationRenderer(shot).Flatten(new[] { new Annotation(AnnotationTool.Rectangle, new Point(0, 0), new Point(0.5, 0.5), Colors.Red, 1) });
            var dib = Images.ToDib(flat.Image);
            Check.Equal(40 + 5 * 3 * 4, dib.Length);
            Check.That(BitConverter.ToInt32(dib, 4) == 5 && BitConverter.ToInt32(dib, 8) == 3 && BitConverter.ToInt16(dib, 14) == 32, "文件头");
            var want = ScreenshotSamples.Pixels(shot.Image);
            for (int y = 0; y < 3; y++) for (int x = 0; x < 5; x++)
                Check.Equal(unchecked((int)0xFF000000) | want[y * 5 + x], BitConverter.ToInt32(dib, 40 + ((2 - y) * 5 + x) * 4), $"{x},{y}");
        }

        public static void 编码耗时_4K()
        {
            var shot = ScreenshotSamples.Make(3840, 2160, (x, y) => (x / 9 % 5 == 0 && y / 14 % 2 == 0) ? 0x202020 + (x * y & 63) : 0xFAFAFA, 2);
            var watch = Stopwatch.StartNew();
            Images.ToPng(shot.Image);
            double png = watch.Elapsed.TotalMilliseconds; watch.Restart();
            Images.ToDib(shot.Image);
            double dib = watch.Elapsed.TotalMilliseconds; watch.Restart();
            new AnnotationRenderer(shot).Flatten(new[] { new Annotation(AnnotationTool.Mosaic, new Point(0, 0), new Point(900, 900), Colors.Red, 1) });
            Harness.Print($"      PNG {png:F0}ms，DIB {dib:F0}ms，合成标注 {watch.Elapsed.TotalMilliseconds:F0}ms");
        }
    }
}
