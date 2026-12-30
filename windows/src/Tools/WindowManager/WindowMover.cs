using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;

namespace Toolbox
{
    /// 真正去挪动别的应用的窗口。
    ///
    /// 改位置的请求都是"发出去就返回"，由对方自己处理，再回头量结果。对方卡住时，Penknife 不会跟着卡住。
    /// 量结果要等，所以 Perform 在后台线程上调用。
    public static class WindowMover
    {
        public enum Outcome { Done, NoWindow, FullScreen, SingleDisplay, Elevated, NotResponding, Refused }

        [DllImport("user32", SetLastError = true)] private static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hh, uint flags);

        private const uint Quiet = Native.SWP_NOZORDER | Native.SWP_NOACTIVATE | Native.SWP_ASYNCWINDOWPOS;
        private static readonly object gate = new object();

        // 桌面、任务栏、开始菜单、任务视图这些系统界面，不能当成窗口来摆。
        private static readonly HashSet<string> systemClasses = new HashSet<string>
        {
            "Progman", "WorkerW", "Shell_TrayWnd", "Shell_SecondaryTrayWnd", "Windows.UI.Core.CoreWindow",
            "XamlExplorerHostIslandWindow", "TopLevelWindowForOverflowXamlIsland", "NotifyIconOverflowWindow", "MultitaskingViewFrame",
        };

        /// 当前最前面、可以摆放的窗口；没有返回空。
        public static IntPtr FrontTarget()
        {
            var h = Native.GetAncestor(Native.GetForegroundWindow(), 2);
            return IsTarget(h) ? h : IntPtr.Zero;
        }

        public static bool IsTarget(IntPtr h)
        {
            if (h == IntPtr.Zero || !Native.IsWindowVisible(h) || Native.IsIconic(h) || Native.IsCloaked(h)) return false;
            if (systemClasses.Contains(Native.ClassName(h))) return false;
            Native.GetWindowThreadProcessId(h, out uint pid);
            return pid != FrontWindow.OwnPid || HasStyle(h, Native.WS_CAPTION);
        }

        /// 对一个窗口执行一个动作。连按快捷键时一个一个来。
        public static Outcome Perform(IntPtr h, WindowAction action, IReadOnlyList<Display> displays)
        {
            lock (gate) return Move(h, action, displays);
        }

        private static Outcome Move(IntPtr h, WindowAction action, IReadOnlyList<Display> displays)
        {
            if (displays.Count == 0 || !Native.IsWindow(h)) return Outcome.NoWindow;
            if (Native.IsHungAppWindow(h)) return Outcome.NotResponding;
            // 什么都不改地设一次，只为看系统让不让动。对方权限更高时，这里就会被拒绝。
            if (!SetWindowPos(h, IntPtr.Zero, 0, 0, 0, 0, Quiet | Native.SWP_NOMOVE | Native.SWP_NOSIZE))
                return Marshal.GetLastWin32Error() == 5 ? Outcome.Elevated : Outcome.Refused;

            var start = Native.VisibleBounds(h);
            int index = WindowLayout.IndexOf(start, displays.Select(d => d.Bounds).ToArray());
            Display from = displays[index], to = displays[(index + 1) % displays.Count];
            bool maximized = Native.IsZoomed(h);
            if (WindowLayout.IsFullScreen(start, HasStyle(h, Native.WS_CAPTION), maximized, from.Bounds, from.Work)) return Outcome.FullScreen;
            if (action == WindowAction.NextDisplay && displays.Count < 2) return Outcome.SingleDisplay;

            if (action == WindowAction.Maximize && (maximized || HasStyle(h, Native.WS_MAXIMIZEBOX)))
            {
                if (!maximized) Native.ShowWindowAsync(h, Native.SW_MAXIMIZE);
                return Wait(() => Native.IsZoomed(h), 1000) ? Outcome.Done : Outcome.Refused;
            }
            if (maximized)
            {
                // 最大化时的透明边和平时不一样，还原之后才能量。
                Native.ShowWindowAsync(h, Native.SW_RESTORE);
                if (!Wait(() => !Native.IsZoomed(h), 1000)) return Outcome.Refused;
            }

            bool resizable = HasStyle(h, Native.WS_THICKFRAME);
            // 两块显示器缩放不同时，窗口挪过去后会自己再改一次大小，透明边也会变。所以要等它改完，重新量，再摆一次。
            bool crossing = action == WindowAction.NextDisplay && from.Scale != to.Scale;
            var origin = Native.VisibleBounds(h);
            var target = new RECT();
            for (int round = 0; round < 3; round++)
            {
                Native.GetWindowRect(h, out var window);
                var visible = Native.VisibleBounds(h);
                // 固定大小的窗口用它此刻的大小算；位置始终从最初的位置算。
                var frame = resizable ? origin : new RECT(origin.Left, origin.Top, origin.Left + visible.Width, origin.Top + visible.Height);
                target = WindowLayout.Target(action, frame, from.Work, to.Work, resizable);
                if (round > 0) target = WindowLayout.FitActual(target, visible, action == WindowAction.NextDisplay ? to.Work : from.Work);
                if (round > 0 && WindowLayout.Near(visible, target)) break;
                var r = WindowLayout.WithMargins(target, window, visible);
                if (!SetWindowPos(h, IntPtr.Zero, r.Left, r.Top, r.Width, r.Height, Quiet | (resizable ? 0 : Native.SWP_NOSIZE)))
                    return Marshal.GetLastWin32Error() == 5 ? Outcome.Elevated : Outcome.Refused;
                Wait(() => WindowLayout.Near(Native.VisibleBounds(h), target), 200);
                if (crossing && round == 0) Thread.Sleep(150);
            }
            if (maximized && action == WindowAction.NextDisplay) Native.ShowWindowAsync(h, Native.SW_MAXIMIZE);

            // 有最小尺寸的窗口摆不到正好，挪动了就算成功；一点都没动才算不让挪。
            var end = Native.VisibleBounds(h);
            return end.Same(origin) && !WindowLayout.Near(end, target) && !maximized ? Outcome.Refused : Outcome.Done;
        }

        private static bool HasStyle(IntPtr h, int style) => ((long)Native.GetWindowLongPtr(h, Native.GWL_STYLE) & style) == style;

        private static bool Wait(Func<bool> until, int milliseconds)
        {
            var watch = Stopwatch.StartNew();
            while (!until())
            {
                if (watch.ElapsedMilliseconds > milliseconds) return false;
                Thread.Sleep(10);
            }
            return true;
        }
    }
}
