using System;
using System.Runtime.InteropServices;
using System.Windows.Threading;

namespace Toolbox
{
    /// 录制快捷键：录制期间截住键盘，把用户按下的组合交给界面。同一时间只有一处在录。
    ///
    /// 用键盘监听而不是窗口的按键事件，是因为带 Win 的组合、Alt+Tab、截屏键不会送到窗口里。
    public sealed class ShortcutRecorder
    {
        public static readonly ShortcutRecorder Shared = new ShortcutRecorder();

        public enum Outcome { Set, Clear, Cancelled }

        /// 正在录的是哪一处；没有在录时为 null。
        public object Owner { get; private set; }
        private Action<Outcome, KeyCombo> onResult;
        private MessageThread thread;
        private Native.HookProc proc;
        private IntPtr hook;
        private Dispatcher dispatcher;
        private volatile bool active;
        /// 已经录到的主键，在等它松开；没有时为 0。
        private volatile int captured;
        private Action finish;

        public void Start(object owner, Action<Outcome, KeyCombo> onResult)
        {
            Stop();
            dispatcher = Dispatcher.CurrentDispatcher;
            // 已有的快捷键先暂停，否则按到它们会直接执行，录不下来。
            HotKeyCenter.Shared.Suspend();
            proc = Handle;
            captured = 0;
            active = true;
            try
            {
                thread = new MessageThread("录制快捷键", () =>
                {
                    hook = Native.SetWindowsHookEx(13, proc, Native.GetModuleHandle(null), 0);
                    if (hook == IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
                }, () => Native.UnhookWindowsHookEx(hook));
            }
            catch (Exception e)
            {
                active = false;
                HotKeyCenter.Shared.Resume();
                Log.Info("录制快捷键启动失败：" + e.Message);
                Toast.Show("没法开始录制，请重新打开 Penknife 再试。", 3);
                return;
            }
            Owner = owner;
            this.onResult = onResult;
        }

        public void Stop() => Finish(Outcome.Cancelled, null);

        private void Finish(Outcome outcome, KeyCombo combo)
        {
            if (Owner == null) return;
            active = false;
            Owner = null;
            var callback = onResult;
            onResult = null;
            thread.Stop();
            thread = null;
            HotKeyCenter.Shared.Resume();
            callback?.Invoke(outcome, combo);
        }

        private IntPtr Handle(int code, IntPtr w, IntPtr l)
        {
            var info = code >= 0 ? (Native.KBDLLHOOKSTRUCT)Marshal.PtrToStructure(l, typeof(Native.KBDLLHOOKSTRUCT)) : default;
            // Penknife 不在最前面时不碰用户的按键。
            if (code < 0 || !active || info.dwExtraInfo == KeySender.Tag || !FrontWindow.IsOurs())
                return Native.CallNextHookEx(hook, code, w, l);

            int key = (int)info.vkCode;
            if (KeyCombo.IsModifier(key)) return Native.CallNextHookEx(hook, code, w, l);
            bool down = (int)w == Native.WM_KEYDOWN || (int)w == Native.WM_SYSKEYDOWN;
            if (captured != 0)
            {
                if (!down && key == captured) dispatcher.BeginInvoke(finish);
                return new IntPtr(1);
            }
            if (!down) return new IntPtr(1);

            var held = SideKeyHook.HeldModifiers();
            var mods = held[0] | held[1];
            if ((mods & (Mods.Win | Mods.Alt)) != 0) KeySender.Nudge();
            if (mods == Mods.None && key == 0x1B) Capture(key, Outcome.Cancelled, null);
            else if (mods == Mods.None && (key == 0x08 || key == 0x2E)) Capture(key, Outcome.Clear, null);
            else
            {
                var combo = new KeyCombo(key, mods);
                if (combo.IsValid) Capture(key, Outcome.Set, combo);
                else System.Media.SystemSounds.Beep.Play();
            }
            return new IntPtr(1);
        }

        /// 录到以后继续拦着这个键，等它松开才结束。马上结束的话，按得稍久一点，
        /// 后面的自动重复就会触发刚录好的快捷键；录 Alt+F4 还会把窗口关掉。
        private void Capture(int key, Outcome outcome, KeyCombo combo)
        {
            var owner = Owner;
            finish = () => { if (Owner != null && Owner == owner) Finish(outcome, combo); };
            captured = key;
            dispatcher.BeginInvoke(new Action(() =>
            {
                // 松开的那一下可能收不到（例如切到了别的窗口），最多等 2 秒。
                var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
                var pending = finish;
                timer.Tick += (s, e) => { timer.Stop(); if (finish == pending) pending(); };
                timer.Start();
            }));
        }
    }
}
