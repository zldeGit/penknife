using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;

namespace Toolbox
{
    /// 判断一次按键是放行、拦下，还是触发某个动作。纯逻辑，方便单独测试。
    public sealed class SideKeyFilter
    {
        public enum Kind { Pass, Consume, Trigger }
        public struct Result { public Kind Kind; public int Id; }

        private volatile Dictionary<int, KeyValuePair<int, KeyCombo>[]> routes = new Dictionary<int, KeyValuePair<int, KeyCombo>[]>();
        /// 被拦下、还没松开的键，和它最近一次按下的时间（毫秒）。
        private readonly Dictionary<int, uint> consumed = new Dictionary<int, uint>();

        public void Update(Dictionary<int, KeyCombo> bindings) =>
            routes = bindings.GroupBy(p => p.Value.Key).ToDictionary(g => g.Key, g => g.ToArray());

        /// 命中之后，这个键的重复按下和松开也一并拦下，前台应用不会看到半截按键。
        public Result Handle(int key, bool isDown, Func<Mods[]> modifiers, uint time = 0)
        {
            if (!isDown) return new Result { Kind = consumed.Remove(key) ? Kind.Consume : Kind.Pass };
            if (consumed.TryGetValue(key, out uint last))
            {
                // 前台换成管理员窗口后，松开的那一下我们收不到。按住不放时系统最多隔 1 秒重复一次，隔得更久就是新按的。
                bool repeated = unchecked(time - last) < 1200;
                if (repeated)
                {
                    consumed[key] = time;
                    return new Result { Kind = Kind.Consume };
                }
                consumed.Remove(key);
            }
            if (!routes.TryGetValue(key, out var candidates)) return new Result();
            var held = modifiers();
            foreach (var pair in candidates)
            {
                if (!pair.Value.Matches(held[0], held[1])) continue;
                consumed[key] = time;
                return new Result { Kind = Kind.Trigger, Id = pair.Key };
            }
            return new Result();
        }
    }

    /// 能分清左右修饰键的键盘监听。只拦截命中的组合，其余按键原样放行。
    public sealed class SideKeyHook
    {
        private readonly SideKeyFilter filter = new SideKeyFilter();
        private readonly MessageThread thread;
        private readonly Native.HookProc proc;
        private readonly Action<int> onTrigger;
        private IntPtr hook;

        public SideKeyHook(Action<int> onTrigger)
        {
            this.onTrigger = onTrigger;
            proc = Handle;
            thread = new MessageThread("左右修饰键快捷键", () =>
            {
                hook = Native.SetWindowsHookEx(13, proc, Native.GetModuleHandle(null), 0);
                if (hook == IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            }, () => Native.UnhookWindowsHookEx(hook));
        }

        public void Update(Dictionary<int, KeyCombo> bindings) => filter.Update(bindings);
        public void Stop() => thread.Stop();

        private IntPtr Handle(int code, IntPtr w, IntPtr l)
        {
            if (code >= 0)
            {
                var info = (Native.KBDLLHOOKSTRUCT)Marshal.PtrToStructure(l, typeof(Native.KBDLLHOOKSTRUCT));
                // Penknife 自己替用户按的键不处理，免得转圈触发。
                if (info.dwExtraInfo != KeySender.Tag)
                {
                    int message = (int)w;
                    bool down = message == Native.WM_KEYDOWN || message == Native.WM_SYSKEYDOWN;
                    var result = filter.Handle((int)info.vkCode, down, HeldModifiers, info.time);
                    if (result.Kind == SideKeyFilter.Kind.Trigger)
                    {
                        // 主键被拦下后，系统以为 Alt 或 Win 是单独按了一下，松开时会弹出菜单。补一个无意义的键避免这件事。
                        KeySender.Nudge();
                        onTrigger(result.Id);
                    }
                    if (result.Kind != SideKeyFilter.Kind.Pass) return new IntPtr(1);
                }
            }
            return Native.CallNextHookEx(hook, code, w, l);
        }

        /// 现在左边、右边各按着哪些修饰键。
        public static Mods[] HeldModifiers()
        {
            Mods Read(int ctrl, int alt, int shift, int win) =>
                (Native.IsKeyDown(ctrl) ? Mods.Ctrl : 0) | (Native.IsKeyDown(alt) ? Mods.Alt : 0)
                | (Native.IsKeyDown(shift) ? Mods.Shift : 0) | (Native.IsKeyDown(win) ? Mods.Win : 0);
            return new[] { Read(0xA2, 0xA4, 0xA0, 0x5B), Read(0xA3, 0xA5, 0xA1, 0x5C) };
        }
    }
}
