using System;
using System.Runtime.InteropServices;

namespace Toolbox
{
    [Flags]
    public enum InputKinds { None = 0, Mouse = 1, Keyboard = 2 }

    /// 旁听鼠标和键盘。用的是系统的"原始输入"：只收一份副本，不拦截，也不会拖慢输入。
    /// 点击反馈和显示按键共用一条线程，两个都不需要时线程停掉。公开的方法只从界面线程调用。
    public sealed class InputListener : IDisposable
    {
        [DllImport("user32")] private static extern uint GetQueueStatus(uint flags);

        private const uint Configure = Native.WM_APP + 1, Suspend = Native.WM_APP + 2, WM_TIMER = 0x0113, RawInputWaiting = 0x0400;

        private readonly KeyTracker keys;
        private readonly Action<string> onKey;
        private MessageThread thread;
        private RawWindow window;
        private MouseClickFeedback clicks;
        // 旁听线程写、其他线程只读。
        private volatile InputKinds active;
        private int packets;
        private bool suspended;

        /// onKey 在旁听线程上调用，参数是要显示的文字。
        public InputListener(KeyTracker keys, Action<string> onKey)
        {
            this.keys = keys;
            this.onKey = onKey;
        }

        public InputKinds Active => active;
        /// 收到过多少条消息，只计数。
        public int Packets => packets;
        public IntPtr Window => window?.Handle ?? IntPtr.Zero;
        public uint ThreadId { get; private set; }

        /// 改成只旁听这几样，返回实际听上的。
        public InputKinds Update(InputKinds wanted)
        {
            if (wanted == InputKinds.None)
            {
                Stop();
                return InputKinds.None;
            }
            if (thread == null)
            {
                try { thread = new MessageThread("键鼠旁听", SetUp, TearDown); }
                catch (Exception e)
                {
                    Log.Info("启动键鼠旁听失败：" + e.Message);
                    return InputKinds.None;
                }
                SetSuspended(suspended);
            }
            Native.SendMessage(window.Handle, Configure, new IntPtr((int)wanted), IntPtr.Zero);
            if (active == InputKinds.None) Stop();
            return active;
        }

        /// 截图框选开始时要等光圈真的收起来才返回，否则会被拍进画面。
        public void SetSuspended(bool value)
        {
            suspended = value;
            if (thread != null) Native.SendMessage(window.Handle, Suspend, new IntPtr(value ? 1 : 0), IntPtr.Zero);
        }

        private void Stop()
        {
            thread?.Stop();
            thread = null;
        }

        public void Dispose() => Stop();

        // MARK: 以下都在旁听线程上

        private void SetUp()
        {
            ThreadId = Native.GetCurrentThreadId();
            window = RawWindow.MessageOnly(OnMessage);
            clicks = new MouseClickFeedback(window.Handle);
        }

        private void TearDown()
        {
            Listen(InputKinds.None);
            clicks.Dispose();
            window.Dispose();
        }

        private void Listen(InputKinds wanted)
        {
            if (wanted == active) return;
            var before = active;
            var now = (Register(2, InputKinds.Mouse, wanted) | Register(6, InputKinds.Keyboard, wanted));
            if ((now & InputKinds.Mouse) == 0) clicks.Reset();
            if ((now & ~before & InputKinds.Keyboard) != 0) keys.Reset(Native.IsKeyDown);
            active = now;
        }

        private InputKinds Register(ushort usage, InputKinds kind, InputKinds wanted)
        {
            bool on = (wanted & kind) != 0;
            if (on == ((active & kind) != 0)) return active & kind;
            // 0x100：不在前台也收；1：取消登记，这时不能带窗口。
            var device = new Native.RAWINPUTDEVICE { usUsagePage = 1, usUsage = usage, dwFlags = on ? 0x100u : 1u, hwndTarget = on ? window.Handle : IntPtr.Zero };
            if (Native.RegisterRawInputDevices(new[] { device }, 1, (uint)Marshal.SizeOf(typeof(Native.RAWINPUTDEVICE)))) return on ? kind : 0;
            Log.Info($"登记原始输入失败（{kind}，{(on ? "开" : "关")}）：{Marshal.GetLastWin32Error()}");
            return 0;
        }

        private IntPtr? OnMessage(uint message, IntPtr w, IntPtr l)
        {
            switch (message)
            {
                case Native.WM_INPUT:
                    Read(l);
                    // 交回系统收尾，由它释放这条消息占的内存。
                    return null;
                case WM_TIMER:
                    clicks.OnTimer();
                    return IntPtr.Zero;
                case Configure:
                    Listen((InputKinds)(int)w);
                    return IntPtr.Zero;
                case Suspend:
                    clicks.Suspended = w != IntPtr.Zero;
                    return IntPtr.Zero;
            }
            return null;
        }

        private unsafe void Read(IntPtr handle)
        {
            const int capacity = 64;
            byte* data = stackalloc byte[capacity];
            uint size = capacity;
            uint length = Native.GetRawInputData(handle, 0x10000003, new IntPtr(data), ref size, RawPacket.HeaderSize);
            if (length > capacity || !RawPacket.TryRead(data, (int)length, out var packet)) return;
            packets++;
            if (packet.IsMouse) clicks.Handle(packet.Down, packet.Up);
            // Penknife 自己替用户按的键（例如取选中文字时的 Ctrl + C）不显示。
            else if (packet.Extra != (uint)KeySender.Tag)
            {
                // 后面还有没处理的消息时，系统的按键记录已经走到前面去了，不能拿来核对。
                bool caughtUp = (GetQueueStatus(RawInputWaiting) >> 16 & RawInputWaiting) == 0;
                var text = keys.Handle(packet.Key, packet.Scan, packet.Flags, caughtUp ? Native.IsKeyDown : (Func<int, bool>)null);
                if (text != null) onKey(text);
            }
        }
    }

    /// 从系统给的原始数据里取出用得到的几项。
    public struct RawPacket
    {
        /// 64 位系统上固定的头部长度。
        public const uint HeaderSize = 24;

        public bool IsMouse;
        /// 这条消息里按下、松开的鼠标键，每个键占一位：左、右、中、侧键 1、侧键 2。
        public int Down, Up;
        public int Key, Scan, Flags;
        /// 发送方自己带的标记。
        public uint Extra;

        public static unsafe bool TryRead(byte* data, int length, out RawPacket packet)
        {
            packet = new RawPacket();
            if (length < 40) return false;
            uint type = *(uint*)data;
            if (type == 0 && length >= 48)
            {
                packet.IsMouse = true;
                int flags = *(ushort*)(data + 28);
                for (int i = 0; i < 5; i++)
                {
                    packet.Down |= (flags >> (i * 2) & 1) << i;
                    packet.Up |= (flags >> (i * 2 + 1) & 1) << i;
                }
                packet.Extra = *(uint*)(data + 44);
                return true;
            }
            if (type != 1) return false;
            packet.Scan = *(ushort*)(data + 24);
            packet.Flags = *(ushort*)(data + 26);
            packet.Key = *(ushort*)(data + 30);
            packet.Extra = *(uint*)(data + 36);
            return true;
        }
    }
}
