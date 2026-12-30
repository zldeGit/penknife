using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace Toolbox
{
    /// 防休眠要用到的系统能力。单独列出来，是为了在测试里换成假的，不去动真实电脑的电源设置。
    /// 除了读取类的方法，失败都抛 Win32Exception。
    public interface IPowerSystem
    {
        bool HasLid { get; }
        bool HasBattery { get; }
        /// 现在是否接着电源，不知道时为空。
        bool? OnAc();
        /// 阻止系统因空闲而休眠，或阻止屏幕因空闲而关闭。程序退出时系统会自动取消。
        void Hold(bool display, bool on);
        Guid ActiveScheme();
        /// 某个电源计划里"合上盖子"的动作：0 不采取任何操作，1 睡眠，2 休眠，3 关机。计划不存在时为空。
        uint? LidAction(Guid scheme, bool ac);
        void SetAcLidAction(Guid scheme, uint action);
        /// 让改过的电源计划立刻生效。
        void Apply(Guid scheme);
        /// 除了自带的屏幕，有没有别的显示器在用。不知道时为空。
        bool? HasExternalDisplay();
        void Sleep();
        /// 让供电、上盖、电源计划的变化以消息的形式发给某个窗口。
        IDisposable Listen(IntPtr window);
    }

    /// 要监听的几项变化的编号，由系统规定。
    public static class PowerEvents
    {
        public static readonly Guid Source = new Guid("5d3e9a59-e9d5-4b00-a6bd-ff34ff516548"), Lid = new Guid("ba3e0f4d-b817-4094-a2d1-d56379e6a0f3"),
            Scheme = new Guid("31f9f286-5084-42fe-b720-2b0264993763"), LidAction = new Guid("5ca83367-6e45-459f-a27b-476b1d01c936");
    }

    public sealed class PowerSystem : IPowerSystem
    {
        // MARK: 系统接口

        [StructLayout(LayoutKind.Sequential)]
        private struct REASON { public uint Version, Flags; public IntPtr Text, Unused1, Unused2; }
        [StructLayout(LayoutKind.Sequential)]
        private struct SYSTEM_POWER_STATUS { public byte Ac, BatteryFlag, Percent, Saver; public int Life, FullLife; }

        [DllImport("kernel32", SetLastError = true)] private static extern IntPtr PowerCreateRequest(ref REASON r);
        [DllImport("kernel32", SetLastError = true)] private static extern bool PowerSetRequest(IntPtr h, int type);
        [DllImport("kernel32", SetLastError = true)] private static extern bool PowerClearRequest(IntPtr h, int type);
        [DllImport("kernel32")] private static extern bool GetSystemPowerStatus(out SYSTEM_POWER_STATUS s);
        [DllImport("kernel32")] private static extern IntPtr LocalFree(IntPtr p);
        [DllImport("powrprof")] private static extern bool GetPwrCapabilities([Out] byte[] capabilities);
        [DllImport("powrprof")] private static extern uint PowerGetActiveScheme(IntPtr root, out IntPtr scheme);
        [DllImport("powrprof")] private static extern uint PowerSetActiveScheme(IntPtr root, ref Guid scheme);
        [DllImport("powrprof")] private static extern uint PowerReadACValueIndex(IntPtr root, ref Guid scheme, ref Guid group, ref Guid setting, out uint value);
        [DllImport("powrprof")] private static extern uint PowerReadDCValueIndex(IntPtr root, ref Guid scheme, ref Guid group, ref Guid setting, out uint value);
        [DllImport("powrprof")] private static extern uint PowerWriteACValueIndex(IntPtr root, ref Guid scheme, ref Guid group, ref Guid setting, uint value);
        [DllImport("powrprof", SetLastError = true)] private static extern bool SetSuspendState(bool hibernate, bool force, bool noWake);
        [DllImport("ntdll")] private static extern int RtlAdjustPrivilege(int privilege, bool enable, bool thread, out bool was);
        [DllImport("user32", SetLastError = true)] private static extern IntPtr RegisterPowerSettingNotification(IntPtr window, ref Guid setting, uint flags);
        [DllImport("user32")] private static extern bool UnregisterPowerSettingNotification(IntPtr h);
        [DllImport("user32")] private static extern int GetDisplayConfigBufferSizes(uint flags, out uint paths, out uint modes);
        [DllImport("user32")] private static extern int QueryDisplayConfig(uint flags, ref uint paths, [Out] byte[] pathData, ref uint modes, [Out] byte[] modeData, IntPtr topology);

        private static Guid buttons = new Guid("4f971e89-eebd-4455-a8de-9e59040e7347"), lidAction = PowerEvents.LidAction;

        private static void Check(uint error) { if (error != 0) throw new Win32Exception((int)error); }

        // MARK: 能力

        // SYSTEM_POWER_CAPABILITIES 里要用的几个字节的位置：2 有没有上盖，20 是不是"新式待机"，30 有没有电池。
        private readonly byte[] capabilities = new byte[128];

        public PowerSystem()
        {
            GetPwrCapabilities(capabilities);
            HasBattery = capabilities[30] != 0 && !(GetSystemPowerStatus(out var s) && s.BatteryFlag != 255 && (s.BatteryFlag & 128) != 0);
        }

        public bool HasLid => capabilities[2] != 0;
        public bool HasBattery { get; }
        /// 新式待机：没有传统的睡眠，关掉屏幕就进入低功耗待机。近几年的笔记本多数是这样。
        public bool ModernStandby => capabilities[20] != 0;

        public bool? OnAc()
        {
            if (!GetSystemPowerStatus(out var s) || s.Ac > 1) return null;
            return s.Ac == 1;
        }

        public bool? HasExternalDisplay()
        {
            const uint activeOnly = 2;
            if (GetDisplayConfigBufferSizes(activeOnly, out uint paths, out uint modes) != 0) return null;
            byte[] data = new byte[paths * 72], other = new byte[modes * 64];
            if (QueryDisplayConfig(activeOnly, ref paths, data, ref modes, other, IntPtr.Zero) != 0) return null;
            for (int i = 0; i < paths; i++)
            {
                // 每条 72 字节，第 36 字节起是接口类型。下面四种是机器自带屏幕的接法。
                uint kind = BitConverter.ToUInt32(data, i * 72 + 36);
                if (kind != 0x80000000 && kind != 6 && kind != 11 && kind != 13) return true;
            }
            return false;
        }

        // MARK: 保持唤醒

        private IntPtr request;
        private readonly bool[] held = new bool[2];

        public void Hold(bool display, bool on)
        {
            int type = display ? 0 : 1;
            if (held[type] == on) return;
            if (request == IntPtr.Zero)
            {
                var text = Marshal.StringToHGlobalUni("Penknife 正在保持电脑唤醒");
                var reason = new REASON { Flags = 1, Text = text };
                var h = PowerCreateRequest(ref reason);
                int error = Marshal.GetLastWin32Error();
                Marshal.FreeHGlobal(text);
                if (h == new IntPtr(-1) || h == IntPtr.Zero) throw new Win32Exception(error);
                request = h;
            }
            if (!(on ? PowerSetRequest(request, type) : PowerClearRequest(request, type))) throw new Win32Exception(Marshal.GetLastWin32Error());
            held[type] = on;
            if (!held[0] && !held[1])
            {
                Native.CloseHandle(request);
                request = IntPtr.Zero;
            }
        }

        // MARK: 合盖动作

        public Guid ActiveScheme()
        {
            Check(PowerGetActiveScheme(IntPtr.Zero, out var p));
            try { return (Guid)Marshal.PtrToStructure(p, typeof(Guid)); }
            finally { LocalFree(p); }
        }

        public uint? LidAction(Guid scheme, bool ac)
        {
            uint error = ac ? PowerReadACValueIndex(IntPtr.Zero, ref scheme, ref buttons, ref lidAction, out uint value)
                : PowerReadDCValueIndex(IntPtr.Zero, ref scheme, ref buttons, ref lidAction, out value);
            if (error == 2) return null;
            Check(error);
            return value;
        }

        public void SetAcLidAction(Guid scheme, uint action) => Check(PowerWriteACValueIndex(IntPtr.Zero, ref scheme, ref buttons, ref lidAction, action));
        public void Apply(Guid scheme) => Check(PowerSetActiveScheme(IntPtr.Zero, ref scheme));

        // MARK: 睡眠

        /// 传统睡眠要等到唤醒后才返回，所以在后台线程上调用。
        public void Sleep()
        {
            if (ModernStandby)
            {
                // 新式待机的电脑不支持 SetSuspendState，关掉屏幕就会进入待机。
                Native.PostMessage(Shell.Window, 0x0112, new IntPtr(0xF170), new IntPtr(2));
                return;
            }
            RtlAdjustPrivilege(19, true, false, out _);
            if (!SetSuspendState(false, false, false)) throw new Win32Exception(Marshal.GetLastWin32Error());
        }

        // MARK: 监听

        private sealed class Subscription : IDisposable
        {
            public readonly IntPtr[] Handles = new IntPtr[4];
            public void Dispose()
            {
                foreach (var h in Handles) if (h != IntPtr.Zero) UnregisterPowerSettingNotification(h);
            }
        }

        /// 登记之后，系统会马上把每一项的当前值先发一遍。
        public IDisposable Listen(IntPtr window)
        {
            var result = new Subscription();
            var events = new[] { PowerEvents.Source, PowerEvents.Lid, PowerEvents.Scheme, PowerEvents.LidAction };
            for (int i = 0; i < events.Length; i++)
            {
                result.Handles[i] = RegisterPowerSettingNotification(window, ref events[i], 0);
                if (result.Handles[i] != IntPtr.Zero) continue;
                int error = Marshal.GetLastWin32Error();
                result.Dispose();
                throw new Win32Exception(error);
            }
            return result;
        }
    }
}
