using System;
using System.Runtime.InteropServices;

namespace Toolbox
{
    /// 点击光圈此刻该是什么样子。只算时间，不碰窗口，方便单独测试。时间都是毫秒，由外面传入。
    public sealed class ClickRingState
    {
        public const double ShrinkTime = 95, FadeTime = 150, Opacity = 0.85;

        public struct Frame
        {
            public bool Visible;
            /// 收紧到什么程度，0 是刚按下，1 是收紧完。
            public double Shrink;
            public double Opacity;
            /// 在下一次按下或松开之前不会再变，不用继续播放。
            public bool Settled;
        }

        private int held;
        private double pressedAt, fadeAt;
        private bool visible;

        /// 系统关了动画效果时为 false：直接显示收紧后的样子，松开就消失。
        public bool Animated = true;
        /// 还有键按着。几个键按几个二进制位表示。
        public bool IsHeld => held != 0;

        public void Press(int buttons, double now)
        {
            if (buttons == 0) return;
            held |= buttons;
            pressedAt = now;
            fadeAt = double.PositiveInfinity;
            visible = true;
        }

        /// 最后一个键松开才开始淡出。快速点按也让收紧动画播完。
        public void Release(int buttons, double now)
        {
            if ((held & buttons) == 0) return;
            held &= ~buttons;
            if (held == 0) fadeAt = Math.Max(now, pressedAt + ShrinkTime);
        }

        /// 锁屏、切换用户时松开的消息会丢。用系统报告的真实状态对一遍，免得光圈一直留着。
        /// 刚按下的一小会儿不对，系统的记录可能还没更新。
        public void Correct(int reallyDown, double now)
        {
            if (now - pressedAt >= 50) Release(held & ~reallyDown, now);
        }

        public void Reset()
        {
            held = 0;
            visible = false;
        }

        public Frame At(double now)
        {
            if (visible && now >= fadeAt + (Animated ? FadeTime : 0)) visible = false;
            if (!visible) return new Frame { Settled = true };
            double shrink = Animated ? Curve(0.2, 0.55, 0.25, 1, (now - pressedAt) / ShrinkTime) : 1;
            double fade = Animated ? Curve(0, 0, 0.58, 1, (now - fadeAt) / FadeTime) : 0;
            return new Frame { Visible = true, Shrink = shrink, Opacity = Opacity * (1 - fade), Settled = IsHeld && shrink >= 1 };
        }

        /// 先快后慢的动画曲线，参数含义和 Mac 版、网页里的 cubic-bezier 一样。
        private static double Curve(double x1, double y1, double x2, double y2, double x)
        {
            if (!(x > 0)) return 0;
            if (x >= 1) return 1;
            double At(double a, double b, double t) => 3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * b + t * t * t;
            double low = 0, high = 1;
            for (int i = 0; i < 14; i++)
            {
                double middle = (low + high) / 2;
                if (At(x1, x2, middle) < x) low = middle; else high = middle;
            }
            return At(y1, y2, low);
        }
    }

    /// 一个反复使用的小透明窗口。各帧预先画在一张图里，播放时只告诉系统取哪一格、多透明。
    /// 只能在创建它的线程上使用。
    public sealed class ClickRing : IDisposable
    {
        private const double Side = 32, From = 1.06, To = 0.73;
        public const int Frames = 12;

        private readonly RawWindow window;
        private IntPtr dc, bitmap, monitor;
        private int size, shownFrame = -1;
        private byte shownAlpha;
        private bool visible;

        public ClickRing()
        {
            window = new RawWindow(Native.WS_POPUP,
                Native.WS_EX_LAYERED | Native.WS_EX_TRANSPARENT | Native.WS_EX_TOPMOST | Native.WS_EX_TOOLWINDOW | Native.WS_EX_NOACTIVATE,
                new RECT(), IntPtr.Zero,
                // 跨到缩放比例不同的显示器时，大小由我们自己换，不让系统改。
                (m, w, l) => m == 0x02E0 ? IntPtr.Zero : (IntPtr?)null);
        }

        /// 挪到鼠标处。redetect：按下时重新读显示器的缩放比例，跟随移动时只在换了显示器才读。
        public void Follow(bool redetect)
        {
            Native.GetCursorPos(out var p);
            var now = Native.MonitorFromPoint(p, 2);
            if (redetect || now != monitor)
            {
                monitor = now;
                Prepare((int)Math.Round(Side * Displays.AtCursor().Scale));
            }
            Native.SetWindowPos(window.Handle, Native.HWND_TOPMOST, p.X - size / 2, p.Y - size / 2, 0, 0,
                Native.SWP_NOSIZE | Native.SWP_NOACTIVATE | (redetect ? 0 : Native.SWP_NOZORDER));
        }

        public void Show(ClickRingState.Frame f)
        {
            int frame = (int)Math.Round(f.Shrink * (Frames - 1));
            byte alpha = (byte)Math.Round(f.Opacity * 255);
            if (frame != shownFrame || alpha != shownAlpha)
            {
                Native.GetWindowRect(window.Handle, out var at);
                var position = new POINT(at.Left, at.Top);
                var extent = new Native.SIZE(size, size);
                var source = new POINT(0, frame * size);
                var blend = new Native.BLENDFUNCTION { SourceConstantAlpha = alpha, AlphaFormat = 1 };
                Native.UpdateLayeredWindow(window.Handle, IntPtr.Zero, ref position, ref extent, dc, ref source, 0, ref blend, 2);
                shownFrame = frame;
                shownAlpha = alpha;
            }
            if (visible) return;
            visible = true;
            if (!InputDevicesTool.Passive) Native.ShowWindow(window.Handle, Native.SW_SHOWNA);
        }

        public void Hide()
        {
            if (visible) Native.ShowWindow(window.Handle, Native.SW_HIDE);
            visible = false;
        }

        private void Prepare(int newSize)
        {
            if (newSize == size) return;
            Free();
            var header = new Native.BITMAPINFOHEADER { biSize = 40, biWidth = newSize, biHeight = -newSize * Frames, biPlanes = 1, biBitCount = 32 };
            bitmap = Native.CreateDIBSection(IntPtr.Zero, ref header, 0, out var bits, IntPtr.Zero, 0);
            if (bitmap == IntPtr.Zero) return;
            for (int i = 0; i < Frames; i++)
            {
                var pixels = Draw(newSize, From + (To - From) * i / (Frames - 1));
                Marshal.Copy(pixels, 0, bits + i * pixels.Length, pixels.Length);
            }
            dc = Native.CreateCompatibleDC(IntPtr.Zero);
            Native.SelectObject(dc, bitmap);
            size = newSize;
            shownFrame = -1;
        }

        /// 画一帧：蓝线两侧各留一圈白边，深浅背景下都能辨认，中心透明不挡住点击目标。
        /// zoom 是整个图案的缩放，线宽跟着变。返回 BGRA，颜色已乘过透明度。
        public static byte[] Draw(int size, double zoom)
        {
            double k = size / Side * zoom, radius = (Side / 2 - 5) * k;
            // 像素中心到圆环中线的距离换算成覆盖了多少，边缘就是平滑的。
            double Cover(double distance, double width) => Math.Max(0, Math.Min(1, width * k / 2 - distance + 0.5));
            var pixels = new byte[size * size * 4];
            for (int y = 0; y < size; y++)
                for (int x = 0; x < size; x++)
                {
                    double dx = x + 0.5 - size / 2.0, dy = y + 0.5 - size / 2.0;
                    double d = Math.Abs(Math.Sqrt(dx * dx + dy * dy) - radius);
                    double blue = Cover(d, 2), white = Cover(d, 4) * (1 - blue);
                    int i = (y * size + x) * 4;
                    pixels[i] = (byte)Math.Round(255 * (white + blue));
                    pixels[i + 1] = (byte)Math.Round(255 * white + 122 * blue);
                    pixels[i + 2] = (byte)Math.Round(255 * white);
                    pixels[i + 3] = pixels[i];
                }
            return pixels;
        }

        private void Free()
        {
            if (dc != IntPtr.Zero) Native.DeleteDC(dc);
            if (bitmap != IntPtr.Zero) Native.DeleteObject(bitmap);
            dc = bitmap = IntPtr.Zero;
            size = 0;
        }

        public void Dispose()
        {
            window.Dispose();
            Free();
        }
    }

    /// 按下鼠标时在指针处显示光圈。全部在旁听线程上执行，不经过界面线程，界面忙时光圈也跟手。
    public sealed class MouseClickFeedback : IDisposable
    {
        [DllImport("user32")] private static extern UIntPtr SetTimer(IntPtr h, UIntPtr id, uint ms, IntPtr proc);
        [DllImport("user32")] private static extern bool KillTimer(IntPtr h, UIntPtr id);

        private static readonly UIntPtr timerId = new UIntPtr(1);
        private static readonly int[] buttonKeys = { 0x01, 0x02, 0x04, 0x05, 0x06 };
        private static readonly System.Diagnostics.Stopwatch clock = System.Diagnostics.Stopwatch.StartNew();

        private readonly IntPtr owner;
        private readonly ClickRingState state = new ClickRingState();
        private ClickRing ring;
        private bool suspended, ticking, moved;
        private double followedAt;

        /// owner：接收动画定时器消息的窗口。
        public MouseClickFeedback(IntPtr owner) { this.owner = owner; }

        public bool IsActive => state.IsHeld || ticking;

        /// 截图框选期间暂停。之前按着的键一并忘掉，恢复后松开它不会有反应。
        public bool Suspended
        {
            set
            {
                suspended = value;
                if (value) Reset();
            }
        }

        public void Reset()
        {
            state.Reset();
            Tick(false);
            ring?.Hide();
        }

        /// 一条鼠标消息。down、up 是这条消息里按下和松开的键；都为 0 就是移动。
        /// reallyDown 用来查现在真正按着哪些键，不给就问系统。
        public void Handle(int down, int up, Func<int> reallyDown = null)
        {
            // 鼠标每秒可能移动上千次，没按着键时到这里就结束。
            if (suspended || (down | up) == 0 && !state.IsHeld) return;
            double now = clock.Elapsed.TotalMilliseconds;
            if (down != 0)
            {
                state.Animated = AnimationsEnabled();
                state.Press(down, now);
                if (ring == null) ring = new ClickRing();
                ring.Follow(true);
                followedAt = now;
            }
            state.Release(up, now);
            if ((down | up) == 0)
            {
                state.Correct(reallyDown?.Invoke() ?? PressedButtons(), now);
                moved = state.IsHeld;
            }
            Refresh(now);
        }

        public void OnTimer() => Refresh(clock.Elapsed.TotalMilliseconds);

        private void Refresh(double now)
        {
            // 跟随指针最多每 8 毫秒挪一次，屏幕刷新不了更快；没赶上的由定时器补上最后一次。
            if (moved && now - followedAt >= 8)
            {
                ring?.Follow(false);
                followedAt = now;
                moved = false;
            }
            var frame = state.At(now);
            if (frame.Visible) ring?.Show(frame);
            else ring?.Hide();
            Tick(!frame.Settled || moved);
        }

        private void Tick(bool on)
        {
            if (on == ticking) return;
            ticking = on;
            if (on) SetTimer(owner, timerId, 10, IntPtr.Zero);
            else KillTimer(owner, timerId);
        }

        private static int PressedButtons()
        {
            int mask = 0;
            for (int i = 0; i < buttonKeys.Length; i++) if (Native.IsKeyDown(buttonKeys[i])) mask |= 1 << i;
            return mask;
        }

        private static bool AnimationsEnabled()
        {
            int on = 1;
            Native.SystemParametersInfo(0x1042, 0, ref on, 0);
            return on != 0;
        }

        public void Dispose()
        {
            Reset();
            ring?.Dispose();
            ring = null;
        }
    }
}
