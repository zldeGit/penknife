using System;
using System.Runtime.InteropServices;

namespace Toolbox
{
    /// 让鼠标滚轮反向，触摸板不变。
    ///
    /// 做法：系统把滚动交给各个应用之前先经手一下，吃掉原来的，再发一个方向相反的。
    /// 不开启时什么都不装。放在单独的线程上：它一旦变慢，全系统的鼠标都会跟着卡，不能和别的事挤在一起。
    public sealed class ScrollReverser
    {
        public struct Options
        {
            /// 横向滚动也反向。
            public bool Horizontal;
            /// 由别的软件发出的滚动（例如 UU 远程）也反向。
            public bool FromSoftware;
        }

        private const uint Send = Native.WM_APP + 1;
        private readonly Native.HookProc proc;
        private readonly Native.INPUT[] outgoing = new Native.INPUT[1];
        private readonly int inputSize = Marshal.SizeOf(typeof(Native.INPUT));
        private volatile bool horizontal, fromSoftware;
        private MessageThread thread;
        private RawWindow window;
        private uint lastFraction;
        private bool sawFraction;

        public ScrollReverser() { proc = Handle; }

        public bool IsRunning => thread != null;
        public IntPtr Hook { get; private set; }

        public void Update(Options o)
        {
            horizontal = o.Horizontal;
            fromSoftware = o.FromSoftware;
        }

        /// 开始。系统不让装时返回 false。
        public bool Start()
        {
            if (thread != null) return true;
            try
            {
                thread = new MessageThread("滚轮反向", () =>
                {
                    window = RawWindow.MessageOnly(OnMessage);
                    Hook = Native.SetWindowsHookEx(14, proc, Native.GetModuleHandle(null), 0);
                    if (Hook != IntPtr.Zero) return;
                    int error = Marshal.GetLastWin32Error();
                    window.Dispose();
                    throw new System.ComponentModel.Win32Exception(error);
                }, () =>
                {
                    Native.UnhookWindowsHookEx(Hook);
                    window.Dispose();
                });
                return true;
            }
            catch (Exception e)
            {
                Log.Info("启动滚轮反向失败：" + e.Message);
                return false;
            }
        }

        public void Stop()
        {
            thread?.Stop();
            thread = null;
        }

        /// 该不该反向。普通滚轮一格是 120，触摸板是零碎的小数目，靠这一点区分。
        /// sinceFraction：距离上一次零碎滚动多少毫秒。触摸板滑得快时偶尔正好凑成 120，刚有过零碎滚动就仍按触摸板算。
        public static bool ShouldReverse(int delta, bool sideways, bool injected, Options o, uint sinceFraction)
        {
            if (delta == 0 || sideways && !o.Horizontal) return false;
            if (injected) return o.FromSoftware;
            return IsWholeStep(delta) && sinceFraction > 400;
        }

        private static bool IsWholeStep(int delta) => delta % 120 == 0;

        private unsafe IntPtr Handle(int code, IntPtr w, IntPtr l)
        {
            int message = (int)w;
            if (code >= 0 && (message == Native.WM_MOUSEWHEEL || message == Native.WM_MOUSEHWHEEL))
            {
                var info = (Native.MSLLHOOKSTRUCT*)l;
                if (info->dwExtraInfo != KeySender.Tag && !InputDevicesTool.Passive)
                {
                    int delta = unchecked((short)(info->mouseData >> 16));
                    bool sideways = message == Native.WM_MOUSEHWHEEL, injected = (info->flags & 1) != 0;
                    if (!injected && !IsWholeStep(delta)) { lastFraction = info->time; sawFraction = true; }
                    uint since = sawFraction ? unchecked(info->time - lastFraction) : uint.MaxValue;
                    // 真正的发送放到这个函数返回之后，这里越快返回越好。排不上队就放行原来的，宁可方向不对也不丢滚动。
                    if (ShouldReverse(delta, sideways, injected, new Options { Horizontal = horizontal, FromSoftware = fromSoftware }, since)
                        && Native.PostMessage(window.Handle, Send, new IntPtr(-delta), new IntPtr(sideways ? 1 : 0)))
                        return new IntPtr(1);
                }
            }
            return Native.CallNextHookEx(Hook, code, w, l);
        }

        private IntPtr? OnMessage(uint message, IntPtr w, IntPtr l)
        {
            if (message != Send) return null;
            outgoing[0] = Wheel((int)w, l != IntPtr.Zero);
            Native.SendInput(1, outgoing, inputSize);
            return IntPtr.Zero;
        }

        /// 一次滚动，带着 Penknife 自己的标记，免得又被自己反过来。
        public static Native.INPUT Wheel(int delta, bool sideways) => new Native.INPUT
        {
            u = new Native.INPUTUNION
            {
                mi = new Native.MOUSEINPUT { mouseData = unchecked((uint)delta), dwFlags = sideways ? 0x1000u : 0x0800u, dwExtraInfo = KeySender.Tag }
            }
        };
    }
}
