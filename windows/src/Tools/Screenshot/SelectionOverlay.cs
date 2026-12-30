using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;

namespace Toolbox
{
    /// 框选：每块显示器盖一层定格的画面，用户在上面点选或拖出一块区域。
    public sealed class SelectionOverlay
    {
        private readonly List<SelectionView> views = new List<SelectionView>();
        private HotKeyCenter.Registration keys;
        private Action<Shot> completion;

        public bool IsActive => views.Count > 0;

        /// screens 的所有权交给这里，结束时释放。completion 的参数为 null 表示取消。
        public void Begin(List<FrozenScreen> screens, SelectionLayout layout, Action<Shot> completion)
        {
            this.completion = completion;
            // Penknife 自己的菜单还开着时，鼠标归菜单管，选框会收不到。
            System.Windows.Input.Mouse.Capture(null);
            IgnoreHeldC();
            // 临时占用 Esc 和 C，键盘焦点留在用户原来的窗口，会因失去焦点而收起的窗口不受影响。
            keys = HotKeyCenter.Shared.RegisterPlainKeys(new[]
            {
                new KeyValuePair<int, Action>(0x1B, () => Finish(null, default)),
                new KeyValuePair<int, Action>('C', CopyColor),
            });
            int wheelMode = 0;
            Native.SystemParametersInfo(0x201C, 0, ref wheelMode, 0);
            // 这两种情况下只能让选框自己接收按键：键被别的软件占着；系统设成滚轮只发给当前窗口。
            bool takeFocus = keys == null || wheelMode != 2;

            Native.GetCursorPos(out var mouse);
            foreach (var screen in screens)
            {
                var view = new SelectionView(screen, layout, takeFocus);
                view.OnFinish = rect => Finish(view, rect);
                view.OnCopyColor = CopyColor;
                view.OnStrayWheel = delta => views.FirstOrDefault(v => v.HasMouse)?.Wheel(delta);
                views.Add(view);
            }
            foreach (var view in views)
            {
                view.Show();
                if (view.Screen.Bounds.Contains(mouse.X, mouse.Y))
                {
                    if (takeFocus) FrontWindow.Activate(view.Handle);
                    view.MoveMouse(mouse.X - view.Screen.Bounds.Left, mouse.Y - view.Screen.Bounds.Top);
                }
            }
        }

        public void Cancel() => Finish(null, default);

        private bool heldC;

        /// 截图快捷键本身可能带 C（例如 Ctrl+Shift+C）。松开修饰键时 C 还按着，不能当成"复制颜色"，等它松开过一次再认。
        private async void IgnoreHeldC()
        {
            heldC = Native.IsKeyDown('C');
            while (heldC)
            {
                await System.Threading.Tasks.Task.Delay(30);
                heldC = Native.IsKeyDown('C');
            }
        }

        private void CopyColor()
        {
            var view = views.FirstOrDefault(v => v.HasMouse);
            if (view == null || view.IsDragging || heldC) return;
            var hex = view.HoveredColor;
            Finish(null, default);
            Toast.Show(SystemClipboard.SetText(hex) ? "已复制颜色 " + hex : "剪贴板被别的软件占着，没有复制成功。");
        }

        private void Finish(SelectionView source, RECT? rect)
        {
            var callback = completion;
            if (callback == null) return;
            completion = null;
            HotKeyCenter.Shared.Unregister(keys);
            keys = null;
            Shot shot = null;
            if (source != null && rect != null) shot = source.Screen.Crop(rect.Value);
            foreach (var view in views) view.Dispose();
            views.Clear();
            callback(shot);
        }
    }

    /// 盖在一块显示器上的选框层。
    ///
    /// 直接用系统的绘图接口画：先在内存里的一张画布上只重画变化的那几条，再贴到窗口上。
    /// 鼠标移动时不重画整屏，所以 4K 屏上也跟手，也不会闪。
    public sealed class SelectionView : IDisposable
    {
        public readonly FrozenScreen Screen;
        public Action<RECT?> OnFinish;
        public Action OnCopyColor;
        /// 滚轮发到了这一层，鼠标却在另一块显示器上。
        public Action<int> OnStrayWheel;
        public IntPtr Handle => window.Handle;

        private readonly RawWindow window;
        private readonly SelectionLayout layout;
        private readonly RECT full;
        private readonly double scale;

        // 画布
        private readonly IntPtr canvas, canvasBitmap, oldBitmap, shade, shadeBitmap, oldShade, font, oldFont;

        // 鼠标和选区
        private int mouseX, mouseY, startX, startY;
        public bool HasMouse { get; private set; }
        private bool pressed;
        private List<RECT> candidates = new List<RECT>();
        private int level;
        private int wheel;
        private readonly Stopwatch sinceDetect = Stopwatch.StartNew();
        private bool detectScheduled, disposed;
        private int querySerial;

        public SelectionView(FrozenScreen screen, SelectionLayout layout, bool takeFocus)
        {
            Screen = screen;
            this.layout = layout;
            scale = screen.Display.Scale;
            full = new RECT(0, 0, screen.Width, screen.Height);

            canvas = Native.CreateCompatibleDC(IntPtr.Zero);
            canvasBitmap = FrozenScreen.CreateBitmap(canvas, full.Width, full.Height, out _);
            oldBitmap = Native.SelectObject(canvas, canvasBitmap);
            // 一个黑色像素，拉伸后半透明地盖上去就是压暗。
            shade = Native.CreateCompatibleDC(IntPtr.Zero);
            shadeBitmap = FrozenScreen.CreateBitmap(shade, 1, 1, out _);
            oldShade = Native.SelectObject(shade, shadeBitmap);
            font = Native.CreateFont(-(int)Math.Round(12 * scale), 0, 0, 0, 500, 0, 0, 0, 1, 0, 0, 5, 0, "Microsoft YaHei UI");
            oldFont = Native.SelectObject(canvas, font);
            Native.SetBkMode(canvas, 1);

            Compose(full);
            window = new RawWindow(Native.WS_POPUP, Native.WS_EX_TOPMOST | Native.WS_EX_TOOLWINDOW | (takeFocus ? 0 : Native.WS_EX_NOACTIVATE), screen.Bounds, IntPtr.Zero, Handle_);
            // 选框自己接收按键时，中文输入法会先把 C 吃掉，所以不让它用输入法。
            ImmAssociateContext(Handle, IntPtr.Zero);
        }

        [System.Runtime.InteropServices.DllImport("imm32")] private static extern IntPtr ImmAssociateContext(IntPtr h, IntPtr context);

        public void Show() => Native.SetWindowPos(Handle, Native.HWND_TOPMOST, Screen.Bounds.Left, Screen.Bounds.Top, full.Width, full.Height,
            Native.SWP_SHOWWINDOW | Native.SWP_NOACTIVATE);

        public void Dispose()
        {
            if (disposed) return;
            disposed = true;
            window.Dispose();
            Native.SelectObject(canvas, oldFont);
            Native.DeleteObject(font);
            Native.SelectObject(canvas, oldBitmap);
            Native.DeleteObject(canvasBitmap);
            Native.DeleteDC(canvas);
            Native.SelectObject(shade, oldShade);
            Native.DeleteObject(shadeBitmap);
            Native.DeleteDC(shade);
            Screen.Dispose();
        }

        // MARK: 消息

        private IntPtr? Handle_(uint msg, IntPtr w, IntPtr l)
        {
            int x = Native.LoWord(l), y = Native.HiWord(l);
            switch ((int)msg)
            {
                case Native.WM_ERASEBKGND: return new IntPtr(1);
                case Native.WM_PAINT:
                    var dc = Native.BeginPaint(Handle, out var p);
                    var r = p.rcPaint;
                    Native.BitBlt(dc, r.Left, r.Top, r.Width, r.Height, canvas, r.Left, r.Top, 0x00CC0020);
                    Native.EndPaint(Handle, ref p);
                    return IntPtr.Zero;
                case Native.WM_SETCURSOR:
                    Native.SetCursor(Native.LoadCursor(IntPtr.Zero, new IntPtr(32515)));
                    return new IntPtr(1);
                case Native.WM_MOUSEMOVE:
                    MoveMouse(x, y);
                    return IntPtr.Zero;
                case Native.WM_LBUTTONDOWN:
                    pressed = true;
                    startX = Clamp(x, full.Width);
                    startY = Clamp(y, full.Height);
                    Native.SetCapture(Handle);
                    // 快速移动后立刻点按也要用落点的边界，不能沿用上一处的蓝框。
                    MoveMouse(x, y, detectNow: true);
                    return IntPtr.Zero;
                case Native.WM_LBUTTONUP:
                    if (!pressed) return IntPtr.Zero;
                    MoveMouse(x, y);
                    bool dragged = IsDragging;
                    var target = Current;
                    pressed = false;
                    Native.ReleaseCapture();
                    if (!dragged || target.Width >= 3 && target.Height >= 3) OnFinish(target);
                    else Redraw();
                    return IntPtr.Zero;
                case Native.WM_CAPTURECHANGED:
                    if (pressed) { pressed = false; Redraw(); }
                    return IntPtr.Zero;
                case Native.WM_RBUTTONUP:
                    OnFinish(null);
                    return IntPtr.Zero;
                case Native.WM_MOUSEWHEEL:
                    if (HasMouse) Wheel(Native.HiWord(w));
                    else OnStrayWheel?.Invoke(Native.HiWord(w));
                    return IntPtr.Zero;
                case Native.WM_KEYDOWN:
                    if ((int)w == 0x1B) OnFinish(null);
                    else if ((int)w == 'C') OnCopyColor?.Invoke();
                    return IntPtr.Zero;
                case 0x02A3: // 鼠标离开，去了另一块显示器
                    if (!pressed) { HasMouse = false; candidates.Clear(); Redraw(); }
                    return IntPtr.Zero;
            }
            return null;
        }

        [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
        private struct TRACKMOUSEEVENT { public int cbSize, dwFlags; public IntPtr hwnd; public int dwHoverTime; }
        [System.Runtime.InteropServices.DllImport("user32")] private static extern bool TrackMouseEvent(ref TRACKMOUSEEVENT t);

        private static int Clamp(int v, int limit) => Math.Max(0, Math.Min(v, limit));

        public void MoveMouse(int x, int y, bool detectNow = false)
        {
            mouseX = Clamp(x, full.Width);
            mouseY = Clamp(y, full.Height);
            if (!HasMouse)
            {
                HasMouse = true;
                var t = new TRACKMOUSEEVENT { cbSize = 24, dwFlags = 2, hwnd = Handle };
                TrackMouseEvent(ref t);
                detectNow = true;
            }
            if (!IsDragging)
            {
                if (detectNow || sinceDetect.ElapsedMilliseconds >= 30) Detect();
                else if (!detectScheduled)
                {
                    detectScheduled = true;
                    Delay(30, () => { detectScheduled = false; if (!IsDragging) Detect(); });
                }
            }
            Redraw();
        }

        private void Delay(int ms, Action action)
        {
            var timer = new System.Windows.Threading.DispatcherTimer(System.Windows.Threading.DispatcherPriority.Input) { Interval = TimeSpan.FromMilliseconds(ms) };
            timer.Tick += (s, e) => { timer.Stop(); if (!disposed) action(); };
            timer.Start();
        }

        public void Wheel(int delta)
        {
            if (IsDragging || candidates.Count < 2) return;
            wheel += delta;
            if (Math.Abs(wheel) < 120) return;
            level = Math.Max(0, Math.Min(level + Math.Sign(wheel), candidates.Count - 1));
            wheel = 0;
            Redraw();
        }

        // MARK: 自动框选

        /// 先用马上就有的信息（窗口、画面里的矩形）画出蓝框，控件边界问到之后再细化。
        private unsafe void Detect()
        {
            sinceDetect.Restart();
            int sx = mouseX + Screen.Bounds.Left, sy = mouseY + Screen.Bounds.Top;
            var target = layout.WindowAt(sx, sy);
            var visual = FrozenEdges.Find((int*)Screen.Bits, full.Width, full.Height, scale, mouseX, mouseY)?.Offset(Screen.Bounds.Left, Screen.Bounds.Top);
            int minimum = (int)(16 * scale);
            int serial = ++querySerial;
            // 只沿用同一个窗口的：鼠标刚移到盖在上面的另一个窗口时，后面那个窗口的控件不算数。
            var known = (target != null && target == lastTarget ? lastElements : new List<RECT>()).Where(r => r.Contains(sx, sy)).ToList();
            SetCandidates(SelectionLayout.Candidates(known, visual, target?.Rect, Screen.Bounds, minimum));
            if (target != null) Refine(target, sx, sy, visual, minimum, serial);
        }

        private List<RECT> lastElements = new List<RECT>();
        private SelectionLayout.WindowInfo lastTarget;

        private async void Refine(SelectionLayout.WindowInfo target, int sx, int sy, RECT? visual, int minimum, int serial)
        {
            var elements = await target.Elements.Query(sx, sy);
            // 等的时候鼠标又动了或已经结束，这次的结果作废。
            if (disposed || serial != querySerial) return;
            lastElements = elements;
            lastTarget = target;
            SetCandidates(SelectionLayout.Candidates(elements, visual, target.Rect, Screen.Bounds, minimum));
            Redraw();
        }

        private void SetCandidates(List<RECT> next)
        {
            // 鼠标指到了别的东西上：滚轮调过的层数作废，回到最细的一层。
            if (candidates.Count == 0 || !next[0].Same(candidates[0])) level = 0;
            candidates = next;
            level = Math.Min(level, candidates.Count - 1);
        }

        public bool IsDragging => pressed && (Math.Abs(mouseX - startX) > 4 * scale || Math.Abs(mouseY - startY) > 4 * scale);

        /// 现在框着的范围。
        private RECT Current => IsDragging
            ? new RECT(Math.Min(startX, mouseX), Math.Min(startY, mouseY), Math.Max(startX, mouseX), Math.Max(startY, mouseY))
            : candidates.Count > 0 ? candidates[level] : new RECT();

        public string HoveredColor => "#" + Screen.Color(mouseX, mouseY).ToString("X6");

        // MARK: 画

        private struct Scene
        {
            public RECT Selection, Size, Color;
            public string SizeText, ColorText;
            public int ColorValue, CrossX, CrossY;
            public bool Cross, Dragging;
        }

        private Scene drawn;

        private int Px(double v) => (int)Math.Round(v * scale);

        private Scene Describe()
        {
            var s = new Scene { Selection = Current, Dragging = IsDragging };
            if (!s.Selection.IsEmpty)
            {
                s.SizeText = $"{s.Selection.Width} × {s.Selection.Height}";
                int w = Measure(s.SizeText) + Px(12), h = Px(22);
                int y = s.Selection.Top - h - Px(4);
                if (y < 0) y = s.Selection.Top + Px(6);
                s.Size = new RECT(s.Selection.Left + Px(4), y, s.Selection.Left + Px(4) + w, y + h);
            }
            if (HasMouse && !s.Dragging)
            {
                s.Cross = true;
                s.CrossX = Math.Min(mouseX, full.Width - 1);
                s.CrossY = Math.Min(mouseY, full.Height - 1);
                s.ColorValue = Screen.Color(mouseX, mouseY);
                s.ColorText = "#" + s.ColorValue.ToString("X6") + "  按 C 复制";
                int w = Measure(s.ColorText) + Px(34), h = Px(26);
                int x = mouseX + Px(16), y = mouseY + Px(16);
                if (x + w > full.Width) x = mouseX - w - Px(16);
                if (y + h > full.Height) y = mouseY - h - Px(16);
                s.Color = new RECT(x, y, x + w, y + h);
            }
            return s;
        }

        private int Measure(string text)
        {
            var r = new RECT();
            Native.DrawText(canvas, text, -1, ref r, 0x420);
            return r.Width;
        }

        private void Redraw()
        {
            if (disposed) return;
            var next = Describe();
            var dirty = Native.CreateRectRgn(0, 0, 0, 0);
            try
            {
                int border = Px(3);
                // 选区变了：需要改亮或改暗的只是新旧两块不重叠的部分，加上两圈边框。
                if (!next.Selection.Same(drawn.Selection) || next.Dragging != drawn.Dragging)
                {
                    Xor(dirty, drawn.Selection, next.Selection);
                    Ring(dirty, drawn.Selection, border);
                    Ring(dirty, next.Selection, border);
                }
                if (next.SizeText != drawn.SizeText || !next.Size.Same(drawn.Size)) { Add(dirty, drawn.Size); Add(dirty, next.Size); }
                if (next.Cross != drawn.Cross || next.CrossX != drawn.CrossX || next.CrossY != drawn.CrossY)
                {
                    foreach (var s in new[] { drawn, next }.Where(s => s.Cross))
                    {
                        Add(dirty, new RECT(0, s.CrossY, full.Width, s.CrossY + 1));
                        Add(dirty, new RECT(s.CrossX, 0, s.CrossX + 1, full.Height));
                        Add(dirty, s.Color);
                    }
                }
                drawn = next;
                if (Native.GetRgnBox(dirty, out var box) <= 1) return;
                Native.SelectClipRgn(canvas, dirty);
                // 十字线横贯整屏，外框几乎是全屏那么大。半透明叠加的耗时按外框算，所以必须一小块一小块地画。
                foreach (var part in Parts(dirty)) Compose(part);
                Native.SelectClipRgn(canvas, IntPtr.Zero);

                var dc = Native.GetDC(Handle);
                Native.SelectClipRgn(dc, dirty);
                Native.BitBlt(dc, box.Left, box.Top, box.Width, box.Height, canvas, box.Left, box.Top, 0x00CC0020);
                Native.SelectClipRgn(dc, IntPtr.Zero);
                Native.ReleaseDC(Handle, dc);
            }
            finally { Native.DeleteObject(dirty); }
        }

        /// 按 drawn 描述的内容重画画布上的一块。
        private void Compose(RECT area)
        {
            area = area.Intersect(full);
            if (area.IsEmpty) return;
            Native.BitBlt(canvas, area.Left, area.Top, area.Width, area.Height, Screen.Dc, area.Left, area.Top, 0x00CC0020);
            var s = drawn.Selection;
            if (s.IsEmpty) Darken(area);
            else
            {
                Darken(area.Intersect(new RECT(0, 0, full.Width, s.Top)));
                Darken(area.Intersect(new RECT(0, s.Bottom, full.Width, full.Height)));
                Darken(area.Intersect(new RECT(0, s.Top, s.Left, s.Bottom)));
                Darken(area.Intersect(new RECT(s.Right, s.Top, full.Width, s.Bottom)));
                int t = drawn.Dragging ? Math.Max(1, Px(1)) : Math.Max(2, Px(2));
                Frame(s, t, drawn.Dragging ? 0xFFFFFF : 0x007AFF);
            }
            if (drawn.Cross)
            {
                Blend(area.Intersect(new RECT(0, drawn.CrossY, full.Width, drawn.CrossY + 1)), 0xFFFFFF, 140);
                Blend(area.Intersect(new RECT(drawn.CrossX, 0, drawn.CrossX + 1, full.Height)), 0xFFFFFF, 140);
            }
            if (!area.Intersect(drawn.Size).IsEmpty) Label(drawn.Size, drawn.SizeText, Px(6));
            if (!area.Intersect(drawn.Color).IsEmpty)
            {
                Label(drawn.Color, drawn.ColorText, Px(26));
                int side = Px(12), x = drawn.Color.Left + Px(8), y = drawn.Color.Top + (drawn.Color.Height - side) / 2;
                var swatch = new RECT(x, y, x + side, y + side);
                Fill(swatch.Inflate(1), 0xFFFFFF);
                Fill(swatch, drawn.ColorValue);
            }
        }

        private void Darken(RECT r) => Blend(r, 0, 80);

        private void Blend(RECT r, int color, byte alpha)
        {
            if (r.IsEmpty) return;
            Paint(shade, new RECT(0, 0, 1, 1), color);
            Native.AlphaBlend(canvas, r.Left, r.Top, r.Width, r.Height, shade, 0, 0, 1, 1, new Native.BLENDFUNCTION { SourceConstantAlpha = alpha });
        }

        private static void Paint(IntPtr dc, RECT r, int color)
        {
            var brush = Native.CreateSolidBrush((uint)((color & 255) << 16 | color & 0xFF00 | color >> 16 & 255));
            Native.FillRect(dc, ref r, brush);
            Native.DeleteObject(brush);
        }

        private void Fill(RECT r, int color) => Paint(canvas, r, color);

        private void Frame(RECT r, int t, int color)
        {
            Fill(new RECT(r.Left, r.Top, r.Right, r.Top + t), color);
            Fill(new RECT(r.Left, r.Bottom - t, r.Right, r.Bottom), color);
            Fill(new RECT(r.Left, r.Top, r.Left + t, r.Bottom), color);
            Fill(new RECT(r.Right - t, r.Top, r.Right, r.Bottom), color);
        }

        private void Label(RECT r, string text, int indent)
        {
            Fill(r, 0x202020);
            Native.SetTextColor(canvas, 0xFFFFFF);
            var t = new RECT(r.Left + indent, r.Top, r.Right, r.Bottom);
            Native.DrawText(canvas, text, -1, ref t, 0x24);
        }

        // MARK: 需要重画的范围

        [System.Runtime.InteropServices.DllImport("gdi32")] private static extern int GetRegionData(IntPtr region, int size, byte[] data);

        /// 组成这片区域的各个矩形，互不重叠。
        private static RECT[] Parts(IntPtr region)
        {
            var data = new byte[GetRegionData(region, 0, null)];
            GetRegionData(region, data.Length, data);
            int At(int i) => BitConverter.ToInt32(data, i);
            var parts = new RECT[At(8)];
            for (int i = 0, o = 32; i < parts.Length; i++, o += 16) parts[i] = new RECT(At(o), At(o + 4), At(o + 8), At(o + 12));
            return parts;
        }

        private static void Add(IntPtr region, RECT r)
        {
            if (r.IsEmpty) return;
            var part = Native.CreateRectRgn(r.Left, r.Top, r.Right, r.Bottom);
            Native.CombineRgn(region, region, part, 2);
            Native.DeleteObject(part);
        }

        private static void Xor(IntPtr region, RECT a, RECT b)
        {
            var x = Native.CreateRectRgn(a.Left, a.Top, a.Right, a.Bottom);
            var y = Native.CreateRectRgn(b.Left, b.Top, b.Right, b.Bottom);
            Native.CombineRgn(x, x, y, 3);
            Native.CombineRgn(region, region, x, 2);
            Native.DeleteObject(x);
            Native.DeleteObject(y);
        }

        private static void Ring(IntPtr region, RECT r, int t)
        {
            if (r.IsEmpty) return;
            Add(region, new RECT(r.Left, r.Top, r.Right, r.Top + t));
            Add(region, new RECT(r.Left, r.Bottom - t, r.Right, r.Bottom));
            Add(region, new RECT(r.Left, r.Top, r.Left + t, r.Bottom));
            Add(region, new RECT(r.Right - t, r.Top, r.Right, r.Bottom));
        }

        /// 测试用：把画布现在的样子取出来。
        public System.Windows.Media.Imaging.BitmapSource Snapshot()
        {
            var copy = new FrozenScreen(Screen.Display);
            try
            {
                Native.BitBlt(copy.Dc, 0, 0, full.Width, full.Height, canvas, 0, 0, 0x00CC0020);
                Native.GdiFlush();
                return copy.Crop(full).Image;
            }
            finally { copy.Dispose(); }
        }
    }
}
