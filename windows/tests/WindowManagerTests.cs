using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading.Tasks;

namespace Toolbox.Tests
{
    public static class WindowManagerTests
    {
        private static readonly RECT area = new RECT(0, 0, 1921, 1040), next = new RECT(1921, 100, 1921 + 3840, 100 + 2080);

        private static void Is(int l, int t, int r, int b, RECT actual, string what) => Check.Equal(new RECT(l, t, r, b).ToString(), actual.ToString(), what);
        private static RECT Target(WindowAction a, RECT frame, bool resizable = true) => WindowLayout.Target(a, frame, area, next, resizable);

        public static void 各动作的目标位置()
        {
            var f = new RECT(100, 50, 900, 650);
            Is(0, 0, 960, 1040, Target(WindowAction.LeftHalf, f), "左半屏");
            Is(960, 0, 1921, 1040, Target(WindowAction.RightHalf, f), "右半屏，和左半屏正好接上");
            Is(0, 0, 1921, 520, Target(WindowAction.TopHalf, f), "上半屏");
            Is(0, 520, 1921, 1040, Target(WindowAction.BottomHalf, f), "下半屏");
            Is(0, 0, 1921, 1040, Target(WindowAction.Maximize, f), "铺满");
            Is(384, 156, 384 + 1153, 156 + 728, Target(WindowAction.CompactCenter, f), "缩小居中");
            Is(560, 220, 1360, 820, Target(WindowAction.Center, f), "居中");
            Is(0, 0, 1921, 1040, Target(WindowAction.Center, new RECT(-50, -50, 3000, 2000)), "比屏幕大的先收到屏幕那么大");
        }

        public static void 换显示器按比例()
        {
            var r = WindowLayout.Target(WindowAction.NextDisplay, new RECT(480, 0, 1440, 520), new RECT(0, 0, 1920, 1040), next, true);
            Is(1921 + 960, 100, 1921 + 2880, 100 + 1040, r, "按比例");
            r = Target(WindowAction.NextDisplay, new RECT(1800, 900, 2600, 1500));
            Check.That(r.Right == next.Right && r.Bottom == next.Bottom, "超出的部分收回来");
            r = Target(WindowAction.NextDisplay, new RECT(1521, 640, 1921, 1040), false);
            Check.That(r.Width == 400 && r.Height == 400, "固定大小的不变");
            Check.That(r.Intersect(next).Same(r), "没有超出新显示器");
        }

        public static void 固定大小的只挪动()
        {
            var f = new RECT(100, 50, 500, 350);
            Is(960, 0, 1360, 300, Target(WindowAction.RightHalf, f, false), "右半屏");
            Is(760, 370, 1160, 670, Target(WindowAction.CompactCenter, f, false), "缩小居中变成居中");
            Is(121, 0, 1921, 300, Target(WindowAction.RightHalf, new RECT(0, 0, 1800, 300), false), "放不下时往左收");
        }

        public static void 缩不小的窗口往回收()
        {
            var work = new RECT(0, 0, 1920, 1040);
            Is(780, 0, 1920, 1040, WindowLayout.FitActual(new RECT(960, 0, 1920, 1040), new RECT(960, 0, 2100, 1040), work), "右半屏但最小宽 1140");
            Is(960, 0, 1920, 1040, WindowLayout.FitActual(new RECT(960, 0, 1920, 1040), new RECT(960, 0, 1920, 1040), work), "正好的不动");
        }

        public static void 透明边补回去()
        {
            var window = new RECT(93, 50, 907, 657);
            var visible = new RECT(100, 50, 900, 650);
            Is(-7, 0, 967, 1047, WindowLayout.WithMargins(new RECT(0, 0, 960, 1040), window, visible), "左右下各多 7");
        }

        public static void 全屏和所在显示器()
        {
            RECT bounds = new RECT(0, 0, 1920, 1080), work = new RECT(0, 0, 1920, 1040);
            Check.That(WindowLayout.IsFullScreen(bounds, false, false, bounds, work), "无标题栏盖满");
            Check.That(WindowLayout.IsFullScreen(bounds, false, true, bounds, work), "用最大化做的全屏");
            Check.That(!WindowLayout.IsFullScreen(bounds, true, true, bounds, bounds), "有标题栏的是最大化");
            Check.That(!WindowLayout.IsFullScreen(work, false, true, bounds, work), "无边框窗口最大化，任务栏还在");
            Check.That(!WindowLayout.IsFullScreen(bounds, false, true, bounds, bounds), "任务栏自动隐藏时的最大化");
            var all = new[] { bounds, bounds.Offset(1920, 0) };
            Check.Equal(1, WindowLayout.IndexOf(new RECT(1800, 0, 2200, 500), all), "重叠多的那块");
            Check.Equal(0, WindowLayout.IndexOf(new RECT(9000, 0, 9100, 100), all), "不重叠算第一块");
        }

        // 屏幕外很远的地方假装有两块显示器，用户看不到窗口在动。
        private static Display Fake(int x) => new Display { Bounds = new RECT(x, -20000, x + 900, -19300), Work = new RECT(x, -20000, x + 900, -19340) };

        public static void 摆放屏幕外的真实窗口()
        {
            var displays = new List<Display> { Fake(-20000), Fake(-19100) };
            const int style = Native.WS_CAPTION | Native.WS_THICKFRAME;
            using (var w = new RawWindow(style, Native.WS_EX_TOOLWINDOW | Native.WS_EX_NOACTIVATE, new RECT(-19900, -19900, -19400, -19500), IntPtr.Zero))
            {
                Native.ShowWindow(w.Handle, Native.SW_SHOWNOACTIVATE);
                Native.GetWindowRect(w.Handle, out var outer);
                Harness.Print($"      系统给的 {outer}，看得见的 {Native.VisibleBounds(w.Handle)}");
                // 没有真人登录的会话里，系统总说窗口不可见，那里不查这一条。
                if (Process.GetCurrentProcess().SessionId != 0) Check.That(WindowMover.IsTarget(w.Handle), "自己有标题栏的窗口可以摆");
                foreach (WindowAction action in new[] { WindowAction.LeftHalf, WindowAction.RightHalf, WindowAction.Maximize, WindowAction.CompactCenter, WindowAction.NextDisplay })
                {
                    var before = Native.VisibleBounds(w.Handle);
                    var expected = WindowLayout.Target(action, before, displays[0].Work, displays[1].Work, true);
                    var watch = Stopwatch.StartNew();
                    Check.Equal(WindowMover.Outcome.Done, Move(w, action, displays), action.ToString());
                    Harness.Print($"      {action} {watch.ElapsedMilliseconds}ms {Native.VisibleBounds(w.Handle)}");
                    Check.Equal(expected.ToString(), Native.VisibleBounds(w.Handle).ToString(), action + " 看得见的边界");
                }
                Check.Equal(WindowMover.Outcome.SingleDisplay, Move(w, WindowAction.NextDisplay, displays.GetRange(1, 1)), "只有一块显示器");

                Native.SetWindowLongPtr(w.Handle, Native.GWL_STYLE, new IntPtr(Native.WS_CAPTION | Native.WS_VISIBLE));
                var size = Native.VisibleBounds(w.Handle);
                Check.Equal(WindowMover.Outcome.Done, Move(w, WindowAction.RightHalf, displays), "固定大小");
                var moved = Native.VisibleBounds(w.Handle);
                Check.That(moved.Width == size.Width && moved.Height == size.Height && !moved.Same(size), "只挪动");

                // 对方不肯挪：把请求的位置改回去。
                w.OnMessage = (m, wp, lp) =>
                {
                    if (m != 0x46) return null;
                    System.Runtime.InteropServices.Marshal.WriteInt32(lp, 32, 0x17);
                    return IntPtr.Zero;
                };
                Check.Equal(WindowMover.Outcome.Refused, Move(w, WindowAction.LeftHalf, displays), "不让挪");
            }
            Check.Equal(WindowMover.Outcome.NoWindow, WindowMover.Perform(new IntPtr(1), WindowAction.Center, displays), "窗口已经没了");
        }

        /// 最大化会让窗口真的出现在屏幕上，所以只在没有人看得到的系统会话（普通 ssh）里跑。
        public static void 最大化和还原()
        {
            if (Process.GetCurrentProcess().SessionId != 0) return;
            var displays = Displays.All();
            using (var w = new RawWindow(Native.WS_CAPTION | Native.WS_THICKFRAME | Native.WS_MAXIMIZEBOX, 0, new RECT(50, 50, 450, 350), IntPtr.Zero))
            {
                Native.ShowWindow(w.Handle, Native.SW_SHOWNOACTIVATE);
                Check.Equal(WindowMover.Outcome.Done, Move(w, WindowAction.Maximize, displays));
                Check.That(Native.IsZoomed(w.Handle), "已最大化");
                Check.Equal(WindowMover.Outcome.Done, Move(w, WindowAction.LeftHalf, displays));
                Check.That(!Native.IsZoomed(w.Handle), "先还原");
                Check.Equal(WindowLayout.Target(WindowAction.LeftHalf, new RECT(), displays[0].Work, new RECT(), true).ToString(), Native.VisibleBounds(w.Handle).ToString(), "左半屏");
                Move(w, WindowAction.Maximize, displays);
                Check.Equal(WindowMover.Outcome.Done, Move(w, WindowAction.NextDisplay, new List<Display> { displays[0], displays[0] }));
                Check.That(Check.Pump(() => Native.IsZoomed(w.Handle)), "移过去再最大化");
            }
            using (var w = new RawWindow(Native.WS_POPUP, 0, displays[0].Bounds, IntPtr.Zero))
            {
                Native.ShowWindow(w.Handle, Native.SW_SHOWNOACTIVATE);
                Check.That(!WindowMover.IsTarget(w.Handle), "自己的无标题小窗口不能摆");
                Check.Equal(WindowMover.Outcome.FullScreen, Move(w, WindowAction.Center, displays));
            }
        }

        private static WindowMover.Outcome Move(RawWindow w, WindowAction action, IReadOnlyList<Display> displays) =>
            Check.Wait(Task.Run(() => WindowMover.Perform(w.Handle, action, displays)));

        public static void 设置页外观()
        {
            SettingsFile.Save("window-manager.json", Json.Parse("{\"combos\":{\"leftHalf\":" + Json.Write(ShortcutBindings.Of(new[] { new KeyCombo(0x25, Mods.Ctrl | Mods.Alt | Mods.Shift) }).ToJson()) + ",\"没有这个动作\":3}}"));
            var tool = new WindowManagerTool();
            Check.Render(tool.CreatePage, "窗口管理", 700, 900);
            tool.Dispose();
        }
    }
}
