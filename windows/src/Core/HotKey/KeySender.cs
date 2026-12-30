using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace Toolbox
{
    /// 替用户按键。
    public static class KeySender
    {
        /// Penknife 自己发出的按键带这个标记，自己的键盘监听见到就跳过。
        public static readonly UIntPtr Tag = new UIntPtr(0x54424F58);

        /// 一个没有任何软件使用的键。按一下它不会有任何效果，只用来告诉系统"刚才有按键"。
        private const ushort NoOpKey = 0xE8;

        private static Native.INPUT Key(int vk, bool up)
        {
            // 方向键、右侧修饰键、Win 键这些要带"扩展键"标记，对方才认得准。
            bool extended = vk == 0xA3 || vk == 0xA5 || vk == 0x5B || vk == 0x5C || (vk >= 0x21 && vk <= 0x2E);
            return new Native.INPUT
            {
                type = 1,
                u = new Native.INPUTUNION
                {
                    ki = new Native.KEYBDINPUT
                    {
                        wVk = (ushort)vk, wScan = (ushort)Native.MapVirtualKey((uint)vk, 0),
                        dwFlags = (up ? 2u : 0) | (extended ? 1u : 0), dwExtraInfo = Tag,
                    }
                }
            };
        }

        private static bool Send(List<Native.INPUT> list) =>
            Native.SendInput((uint)list.Count, list.ToArray(), Marshal.SizeOf(typeof(Native.INPUT))) == list.Count;

        public static void Nudge() => Send(new List<Native.INPUT> { Key(NoOpKey, false), Key(NoOpKey, true) });

        /// 等用户把手里的键全松开，最多等这么多毫秒。返回是否都松开了。
        /// 还按着时替他按复制的话，后面的自动重复会变成单个字母打进文档，把选中的文字盖掉。
        public static async System.Threading.Tasks.Task<bool> WaitReleased(int milliseconds)
        {
            var watch = System.Diagnostics.Stopwatch.StartNew();
            while (AnyKeyDown())
            {
                if (watch.ElapsedMilliseconds > milliseconds) return false;
                await System.Threading.Tasks.Task.Delay(15);
            }
            return true;
        }

        private static bool AnyKeyDown()
        {
            // 从退格键开始，跳过前面的鼠标键；大写锁定、数字锁定、滚动锁定不算。
            for (int vk = 8; vk < 0xFF; vk++) if (vk != 0x14 && vk != 0x90 && vk != 0x91 && Native.IsKeyDown(vk)) return true;
            return false;
        }

        /// 按一次 Ctrl 加某个键。用户手里还按着触发快捷键的那几个修饰键时，先替他松开，免得混进来变成别的组合。
        public static bool PressCtrl(int key)
        {
            var list = new List<Native.INPUT>();
            bool menuKey = false;
            foreach (int vk in new[] { 0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0x5B, 0x5C })
            {
                if (!Native.IsKeyDown(vk)) continue;
                if (vk >= 0xA4 || vk == 0x5B || vk == 0x5C)
                {
                    if (!menuKey) { list.Add(Key(NoOpKey, false)); list.Add(Key(NoOpKey, true)); }
                    menuKey = true;
                }
                list.Add(Key(vk, true));
            }
            list.Add(Key(0xA2, false));
            list.Add(Key(key, false));
            list.Add(Key(key, true));
            list.Add(Key(0xA2, true));
            return Send(list);
        }
    }

    /// 切换前台窗口。
    public static class FrontWindow
    {
        public static bool IsOurs()
        {
            Native.GetWindowThreadProcessId(Native.GetForegroundWindow(), out uint pid);
            return pid == OwnPid;
        }

        public static readonly uint OwnPid = (uint)System.Diagnostics.Process.GetCurrentProcess().Id;

        /// 把一个窗口切到最前面，最小化的会先还原。返回是否真的切过去了。
        public static bool Activate(IntPtr h)
        {
            if (h == IntPtr.Zero || !Native.IsWindow(h)) return false;
            if (Native.IsIconic(h)) Native.ShowWindowAsync(h, Native.SW_RESTORE);
            Native.SetForegroundWindow(h);
            if (Native.GetForegroundWindow() == h) return true;

            // 系统只允许"刚收到用户输入的程序"切换前台。发一次无效按键，让系统把我们算进去，再试一次。
            KeySender.Nudge();
            Native.SetForegroundWindow(h);
            if (Native.GetForegroundWindow() == h) return true;

            uint front = Native.GetWindowThreadProcessId(Native.GetForegroundWindow(), out _), own = Native.GetCurrentThreadId();
            if (front != 0 && front != own && Native.AttachThreadInput(own, front, true))
            {
                Native.BringWindowToTop(h);
                Native.SetForegroundWindow(h);
                Native.AttachThreadInput(own, front, false);
            }
            return Native.GetForegroundWindow() == h;
        }

        /// 对方是不是以管理员身份运行的。系统不让普通权限的程序给它按键、挪它的窗口，按键还不会报错，所以要先问一下。
        /// 做法是什么都不改地"挪"它一次，看系统拒不拒绝。
        public static bool IsProtected(IntPtr h) =>
            !Native.SetWindowPos(h, IntPtr.Zero, 0, 0, 0, 0, Native.SWP_NOMOVE | Native.SWP_NOSIZE | Native.SWP_NOZORDER | Native.SWP_NOACTIVATE | Native.SWP_ASYNCWINDOWPOS)
            && System.Runtime.InteropServices.Marshal.GetLastWin32Error() == 5;

        /// Penknife 的小窗口用完后，把前台还给用户原来的窗口。用户已经自己切走了就不动。
        /// 要在关掉小窗口之前调用：先关的话，系统会自己挑一个窗口顶上，不一定是原来那个。
        public static void Return(IntPtr previous)
        {
            if (previous != IntPtr.Zero && (IsOurs() || Native.GetForegroundWindow() == IntPtr.Zero)) Activate(previous);
        }
    }
}
