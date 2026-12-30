using System;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Toolbox.Tests
{
    public static class InputDevicesRingTests
    {
        private const int Left = 1, Right = 2;

        private static void Near(double expected, double actual, string what) =>
            Check.That(Math.Abs(expected - actual) < 0.01, $"{what} 应约为 {expected}，实际 {actual}");

        public static void 快速点按也播完收紧再淡出()
        {
            var s = new ClickRingState();
            Check.That(!s.At(0).Visible, "没按时不显示");
            s.Press(Left, 1000);
            Near(0, s.At(1000).Shrink, "刚按下");
            s.Release(Left, 1020);
            Check.That(s.At(1050).Shrink > 0.3 && s.At(1050).Shrink < 1, "继续收紧");
            Near(0.85, s.At(1094).Opacity, "收紧完之前不淡");
            Check.That(s.At(1150).Opacity > 0 && s.At(1150).Opacity < 0.85, "淡出中");
            Check.That(s.At(1244).Visible && !s.At(1246).Visible, "淡出 150 毫秒后消失");
            Check.That(s.At(1246).Settled, "消失后不再播放");
        }

        public static void 长按保留到松开()
        {
            var s = new ClickRingState();
            s.Press(Left, 0);
            Check.That(!s.At(50).Settled, "收紧期间在播放");
            var f = s.At(60000);
            Check.That(f.Visible && f.Settled && f.Shrink == 1, "一直保留，且不用定时器");
            s.Release(Left, 60000);
            Check.That(s.At(60149).Visible && !s.At(60151).Visible, "松开后淡出");
        }

        public static void 连点时取消上一次淡出()
        {
            var s = new ClickRingState();
            s.Press(Left, 0);
            s.Release(Left, 10);
            s.Press(Left, 150);
            Near(0.85, s.At(150).Opacity, "重新变实");
            Near(0, s.At(150).Shrink, "重新收紧");
            Check.That(s.At(5000).Visible, "上一次的淡出不再生效");
        }

        public static void 多键同按以最后松开的为准()
        {
            var s = new ClickRingState();
            s.Press(Left, 0);
            s.Press(Right, 100);
            s.Release(Left, 200);
            Check.That(s.At(5000).Visible && s.IsHeld, "还有一个键按着");
            s.Release(4, 5000);
            Check.That(s.IsHeld, "没按过的键松开不算");
            s.Release(Right, 5000);
            Check.That(!s.At(5200).Visible, "都松开");
        }

        public static void 丢了松开的消息也能收掉()
        {
            var s = new ClickRingState();
            s.Press(Left | Right, 0);
            s.Correct(0, 20);
            Check.That(s.IsHeld, "刚按下时不核对");
            s.Correct(Right, 1000);
            Check.That(s.IsHeld, "右键还真的按着");
            s.Correct(0, 2000);
            Check.That(!s.IsHeld && !s.At(2200).Visible, "都没按着，淡出");
        }

        public static void 关了动画就直接显示直接消失()
        {
            var s = new ClickRingState { Animated = false };
            s.Press(Left, 0);
            Check.That(s.At(0).Shrink == 1 && s.At(0).Settled, "直接是收紧后的样子");
            s.Release(Left, 500);
            Check.That(!s.At(500).Visible, "松开就消失");
            s.Press(Left, 1000);
            s.Release(Left, 1010);
            Check.That(s.At(1050).Visible && !s.At(1096).Visible, "点得很快也至少留一会儿");
        }

        /// 直接取窗口的定时器消息。界面线程的消息排在定时器前面，用 Check.Pump 会一直轮不到它。
        private static bool Settle(RawWindow owner, MouseClickFeedback clicks)
        {
            var watch = System.Diagnostics.Stopwatch.StartNew();
            while (clicks.IsActive && watch.ElapsedMilliseconds < 1500)
            {
                while (Native.PeekMessage(out var m, owner.Handle, 0, 0, 1)) Native.DispatchMessage(ref m);
                System.Threading.Thread.Sleep(2);
            }
            return !clicks.IsActive;
        }

        /// 用真的窗口走一遍，但不显示出来。
        public static void 光圈窗口和截图暂停()
        {
            InputDevicesTool.Passive = true;
            var owner = new RawWindow(Native.WS_POPUP, 0, new RECT(), IntPtr.Zero);
            var clicks = new MouseClickFeedback(owner.Handle);
            owner.OnMessage = (m, w, l) => { if (m != 0x113) return null; clicks.OnTimer(); return IntPtr.Zero; };
            try
            {
                clicks.Handle(0, 0, () => throw new Exception("没按键时不该去查"));
                Check.That(!clicks.IsActive, "只移动不启动");
                clicks.Handle(Left, 0);
                Check.That(clicks.IsActive, "按下");
                clicks.Handle(0, 0, () => Left);
                clicks.Handle(0, Left);
                Check.That(Settle(owner, clicks), "淡出后定时器停掉");

                clicks.Handle(Left, 0);
                clicks.Suspended = true;
                Check.That(!clicks.IsActive, "暂停时马上收起");
                clicks.Handle(Right, 0);
                Check.That(!clicks.IsActive, "暂停期间不理会");
                clicks.Suspended = false;
                clicks.Handle(0, Left | Right);
                Check.That(!clicks.IsActive, "恢复后松开之前的键没有反应");
                clicks.Handle(Left, Left);
                Check.That(clicks.IsActive, "一条消息里同时按下松开");
                Check.That(Settle(owner, clicks), "也会自己消失");
            }
            finally { clicks.Dispose(); owner.Dispose(); }
        }

        public static void 光圈图案()
        {
            foreach (int size in new[] { 32, 40, 48, 64 })
            {
                var last = ClickRing.Draw(size, 0.73);
                int middle = (size / 2 * size + size / 2) * 4;
                Check.Equal(0, (int)last[middle + 3], "中心透明");
                for (int i = 0; i < size; i++)
                    foreach (double zoom in new[] { 1.06, 0.73 })
                    {
                        var p = ClickRing.Draw(size, zoom);
                        Check.That(p[i * 4 + 3] == 0 && p[i * size * 4 + 3] == 0, "圆环没有碰到边");
                    }
                for (int i = 0; i < last.Length; i += 4)
                    Check.That(last[i] <= last[i + 3] && last[i + 1] <= last[i + 3] && last[i + 2] <= last[i + 3], "颜色不超过透明度");
            }

            const int gap = 8;
            int[] sizes = { 32, 48, 64 };
            var visual = new DrawingVisual();
            RenderOptions.SetBitmapScalingMode(visual, BitmapScalingMode.NearestNeighbor);
            int columns = 4, cell = 64 * 3 + gap;
            using (var c = visual.RenderOpen())
                for (int row = 0; row < sizes.Length * 2; row++)
                {
                    c.DrawRectangle(row % 2 == 0 ? Brushes.White : Brushes.Black, null, new Rect(0, row * cell, columns * cell, cell));
                    int size = sizes[row / 2];
                    for (int i = 0; i < columns; i++)
                    {
                        var pixels = ClickRing.Draw(size, 1.06 - 0.33 * i / (columns - 1));
                        var image = BitmapSource.Create(size, size, 96, 96, PixelFormats.Pbgra32, null, pixels, size * 4);
                        c.DrawImage(image, new Rect(i * cell + gap / 2, row * cell + gap / 2, 192, 192));
                    }
                }
            var sheet = new RenderTargetBitmap(columns * cell, sizes.Length * 2 * cell, 96, 96, PixelFormats.Pbgra32);
            sheet.Render(visual);
            File.WriteAllBytes(Path.Combine(Harness.OutputDirectory, "光圈.png"), Images.ToPng(sheet));
        }
    }

    public static class InputDevicesScrollTests
    {
        public static void 滚轮反向的判断()
        {
            bool Reverse(int delta, bool sideways = false, bool injected = false, bool horizontal = true, bool software = false, uint since = uint.MaxValue) =>
                ScrollReverser.ShouldReverse(delta, sideways, injected, new ScrollReverser.Options { Horizontal = horizontal, FromSoftware = software }, since);

            Check.That(Reverse(120) && Reverse(-120) && Reverse(-360), "普通滚轮，快滚时几格合成一次");
            Check.That(!Reverse(7) && !Reverse(-119) && !Reverse(0), "触摸板");
            Check.That(!Reverse(120, since: 30), "触摸板滑动中正好凑成一格");
            Check.That(Reverse(120, since: 1000), "停下触摸板再用滚轮");
            Check.That(Reverse(120, sideways: true) && !Reverse(120, sideways: true, horizontal: false), "横向");
            Check.That(Reverse(120, horizontal: false), "只关横向不影响竖向");
            Check.That(!Reverse(120, injected: true) && Reverse(120, injected: true, software: true), "远程软件");
            Check.That(Reverse(30, injected: true, software: true, since: 10), "远程软件发来的零碎滚动也反");
            Check.That(!Reverse(120, sideways: true, injected: true, horizontal: false, software: true), "远程软件的横向也看横向选项");
        }

        public static void 发出去的滚动带标记且方向正确()
        {
            var up = ScrollReverser.Wheel(120, false);
            Check.Equal(0u, up.type);
            Check.Equal(0x0800u, up.u.mi.dwFlags);
            Check.Equal(120u, up.u.mi.mouseData);
            Check.Equal(KeySender.Tag, up.u.mi.dwExtraInfo);
            var side = ScrollReverser.Wheel(-240, true);
            Check.Equal(0x1000u, side.u.mi.dwFlags);
            Check.Equal(-240, unchecked((int)side.u.mi.mouseData));
            Check.Equal(40, Marshal.SizeOf(typeof(Native.INPUT)), "结构大小");
        }
    }

    public static class InputDevicesKeyTests
    {
        private static string Press(KeyTracker t, int key, int scan = 0, int flags = 0) => t.Handle(key, scan, flags, null);

        public static void 默认只显示组合键和功能键()
        {
            Check.Equal(null, KeyTracker.Text('A', Mods.None, false));
            Check.Equal(null, KeyTracker.Text('A', Mods.Shift, false), "大写字母也是普通打字");
            Check.Equal("Ctrl + A", KeyTracker.Text('A', Mods.Ctrl, false));
            Check.Equal("Shift + Win + S", KeyTracker.Text('S', Mods.Win | Mods.Shift, false));
            Check.Equal("回车", KeyTracker.Text(0x0D, Mods.None, false));
            Check.Equal("Shift + ←", KeyTracker.Text(0x25, Mods.Shift, false));
            Check.Equal("F12", KeyTracker.Text(0x7B, Mods.None, false));
            Check.Equal(null, KeyTracker.Text(0x20, Mods.None, false), "空格");
            Check.Equal(null, KeyTracker.Text(0x60, Mods.None, false), "小键盘数字");
            Check.Equal("A", KeyTracker.Text('A', Mods.None, true));
            Check.Equal("空格", KeyTracker.Text(0x20, Mods.None, true));
            Check.Equal(null, KeyTracker.Text(0xE8, Mods.Ctrl, true), "空按键");
        }

        public static void 左右修饰键分开跟踪()
        {
            var t = new KeyTracker();
            Check.Equal(null, Press(t, 0x11), "单按修饰键不显示");
            Press(t, 0x11, flags: 2);
            Press(t, 0x11, flags: 1);
            Check.Equal("Ctrl + C", Press(t, 'C'), "松开左边，右边还按着");
            Press(t, 0x11, flags: 3);
            Check.Equal(null, Press(t, 'C'));
            Press(t, 0x10, scan: 0x2A);
            Press(t, 0x10, scan: 0x36);
            Press(t, 0x10, scan: 0x2A, flags: 1);
            Check.Equal(Mods.Shift, t.Modifiers, "右 Shift 还按着");
            Press(t, 0x10, scan: 0x2A, flags: 3);
            Check.Equal(Mods.Shift, t.Modifiers, "键盘补发的假 Shift 不算");
            Press(t, 0x12);
            Check.Equal("Alt + Shift + Tab", Press(t, 0x09));
            Check.Equal(null, Press(t, 0x09, flags: 1), "松开不显示");
            Check.Equal(null, Press(t, 0xFF), "多余数据");
        }

        public static void 锁屏后不会把打字当成组合键()
        {
            var t = new KeyTracker();
            Press(t, 0x5B, flags: 2);
            Check.Equal("Win + L", t.Handle('L', 0, 0, k => k == 0x5B));
            Check.Equal(null, t.Handle('P', 0, 0, k => false), "Win 早就松开了");
            t.Reset(k => k == 0xA3);
            Check.Equal("Ctrl + K", Press(t, 'K'), "打开时手里正按着 Ctrl");
        }

        public static void 按住不放会重复显示且最多八个()
        {
            var strip = new KeyStrip();
            for (int i = 0; i < 12; i++) strip.Add("←", 1200);
            Check.Equal(8, strip.Children.Count);
            for (int i = 0; i < 8; i++) strip.Add("Ctrl + Alt + Shift + Delete", 1200);
            Check.That(strip.Children.Count >= 2 && strip.Children.Count < 8, "放不下时去掉最早的");
            strip.Add("Ctrl + Alt + Shift + Delete", 50);
            Check.Equal(1, strip.Children.Count, "至少留一个");
        }

        public static void 一点八秒后消失()
        {
            InputDevicesTool.Passive = true;
            var d = new KeystrokeDisplay();
            d.Show("F5");
            Check.That(!Check.Pump(() => d.Strip == null, 1000), "还在");
            d.Show("F6");
            Check.That(!Check.Pump(() => d.Strip == null, 1200), "再按一次重新计时");
            Check.Equal(2, d.Strip.Children.Count);
            Check.That(Check.Pump(() => d.Strip == null, 1500), "消失");
        }

        public static void 外观() => Check.Render(() =>
        {
            var many = new KeyStrip();
            foreach (var t in new[] { "Ctrl + C", "Ctrl + V", "回车", "←", "F5", "Alt + Tab", "Win + Shift + S", "A" }) many.Add(t, 1200);
            return many;
        }, "按键显示", 1200, 80, 1);
    }

    public static class InputDevicesDecodeTests
    {
        private static unsafe RawPacket Read(byte[] data)
        {
            fixed (byte* p = data)
            {
                Check.That(RawPacket.TryRead(p, data.Length, out var packet), "能读");
                return packet;
            }
        }

        private static void Put(byte[] data, int at, int value, int bytes)
        {
            for (int i = 0; i < bytes; i++) data[at + i] = (byte)(value >> (i * 8));
        }

        public static unsafe void 按系统文档的布局读()
        {
            var mouse = new byte[48];
            Put(mouse, 28, 0x0001 | 0x0008 | 0x0040, 2);
            var m = Read(mouse);
            Check.That(m.IsMouse && m.Down == 0b01001 && m.Up == 0b00010, $"左键和侧键按下、右键松开：{m.Down} {m.Up}");
            Put(mouse, 28, 0x0400, 2);
            Put(mouse, 30, 120, 2);
            m = Read(mouse);
            Check.That(m.Down == 0 && m.Up == 0, "滚轮不算按键");

            var key = new byte[40];
            Put(key, 0, 1, 4);
            Put(key, 24, 0x36, 2);
            Put(key, 26, 3, 2);
            Put(key, 30, 0x11, 2);
            Put(key, 36, 0x54424F58, 4);
            var k = Read(key);
            Check.That(!k.IsMouse && k.Scan == 0x36 && k.Flags == 3 && k.Key == 0x11 && k.Extra == (uint)KeySender.Tag, "键盘");
            fixed (byte* p = key) Check.That(!RawPacket.TryRead(p, 20, out _), "太短的不读");
        }
    }

    public static class InputDevicesToolTests
    {
        [DllImport("user32", SetLastError = true)] private static extern uint GetRegisteredRawInputDevices([Out] Native.RAWINPUTDEVICE[] d, ref uint n, uint size);

        /// 系统里登记着的：鼠标记 1，键盘记 2。
        private static int Registered()
        {
            var list = new Native.RAWINPUTDEVICE[8];
            uint n = 8;
            uint count = GetRegisteredRawInputDevices(list, ref n, (uint)Marshal.SizeOf(typeof(Native.RAWINPUTDEVICE)));
            return list.Take((int)count).Sum(d => d.usUsage == 2 ? 1 : d.usUsage == 6 ? 2 : 0);
        }

        /// 线程退出后，系统会把它的编号分给新线程，所以要连开始时间一起比。不在了返回空。
        private static DateTime? ThreadStarted(uint id)
        {
            var t = System.Diagnostics.Process.GetCurrentProcess().Threads.Cast<System.Diagnostics.ProcessThread>().FirstOrDefault(x => x.Id == id);
            try { return t?.StartTime; }
            catch (Exception e) when (e is InvalidOperationException || e is System.ComponentModel.Win32Exception) { return null; }
        }

        public static void 开关之后监听和线程真的停了()
        {
            Check.NeedsDesktop();
            InputDevicesTool.Passive = true;
            SettingsFile.Save("input-devices.json", null);
            using (var tool = new InputDevicesTool())
            {
                Check.Equal(1, Registered(), "默认只听鼠标");
                uint id = tool.Listener.ThreadId;
                var started = ThreadStarted(id);
                Check.That(started != null, "线程在");
                tool.ToggleKeystrokes();
                Check.Equal("开始显示按键", Harness.LastToast);
                Check.Equal(3, Registered());
                Check.Equal(id, tool.Listener.ThreadId, "共用一条线程");
                tool.Change(s => s.ShowsClickFeedback = false);
                Check.Equal(2, Registered(), "只剩键盘");
                Shell.SetCaptureActive(true);
                tool.ToggleKeystrokes();
                Shell.SetCaptureActive(false);
                Check.Equal("已停止显示按键", Harness.LastToast);
                Check.Equal(0, Registered(), "都不听了");
                Check.That(Check.Pump(() => ThreadStarted(id) != started), "线程退出");
                tool.Change(s => s.ShowsClickFeedback = true);
                Check.Equal(1, Registered(), "还能再打开");
            }
            Check.Equal(0, Registered(), "释放后");
        }

        public static void 滚轮监听装上和卸掉()
        {
            InputDevicesTool.Passive = true;
            var scroll = new ScrollReverser();
            Check.That(scroll.Start() && scroll.Start(), "重复开始没有副作用");
            Check.That(scroll.Hook != IntPtr.Zero, "装上了");
            scroll.Stop();
            Check.That(!scroll.IsRunning && !Native.UnhookWindowsHookEx(scroll.Hook), "已经卸掉，再卸会失败");
        }

        public static void 设置存取()
        {
            InputDevicesTool.Passive = true;
            var d = InputDevicesTool.Settings.FromJson(null);
            Check.That(d.ShowsClickFeedback && !d.ReversesScroll && d.ReversesHorizontal && !d.ReversesSoftwareScroll && !d.ShowsAllKeys && d.KeystrokeKeys == null, "默认值");
            var combo = new KeyCombo(0x86, Mods.Ctrl | Mods.Alt | Mods.Shift);
            using (var tool = new InputDevicesTool())
                tool.Change(s =>
                {
                    s.ShowsClickFeedback = false; s.ReversesHorizontal = false; s.ShowsAllKeys = true; s.ReversesSoftwareScroll = true;
                    s.KeystrokeKeys = ShortcutBindings.Of(new[] { combo });
                });
            var again = InputDevicesTool.Settings.FromJson(SettingsFile.Load("input-devices.json"));
            Check.That(!again.ShowsClickFeedback && !again.ReversesHorizontal && again.ShowsAllKeys && again.ReversesSoftwareScroll, "读回来一致");
            Check.That(again.KeystrokeKeys.Contains(combo), "快捷键");
            using (var tool = new InputDevicesTool()) Check.That(!tool.IsShowingKeystrokes, "每次启动都是关的");
            Check.That(HotKeyCenter.Shared.Conflict(combo, null) == null, "释放后快捷键也还回去");
            SettingsFile.Save("input-devices.json", null);
        }

        public static void 设置页外观()
        {
            InputDevicesTool.Passive = true;
            SettingsFile.Save("input-devices.json", null);
            using (var tool = new InputDevicesTool())
            {
                Check.Render(tool.CreatePage, "键盘与鼠标-默认", 760, 560);
                tool.Change(s =>
                {
                    s.ReversesScroll = true;
                    s.KeystrokeKeys = ShortcutBindings.Of(new[] { new KeyCombo('K', Mods.Ctrl | Mods.Alt | Mods.Shift) });
                });
                Check.Render(tool.CreatePage, "键盘与鼠标-全开", 760, 700);
                Check.Equal(1, tool.TrayItems().OfType<MenuItem>().Count(), "托盘项");
            }
            SettingsFile.Save("input-devices.json", null);
        }
    }
}
