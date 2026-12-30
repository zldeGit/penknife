using System;
using System.Runtime.InteropServices;

namespace Toolbox
{
    /// 任务栏右侧的托盘图标。
    public sealed class TrayIcon : IDisposable
    {
        public const int CallbackMessage = Native.WM_APP + 1;

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct NOTIFYICONDATA
        {
            public int cbSize;
            public IntPtr hWnd;
            public int uID, uFlags, uCallbackMessage;
            public IntPtr hIcon;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string szTip;
            public int dwState, dwStateMask;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string szInfo;
            public int uVersion;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string szInfoTitle;
            public int dwInfoFlags;
            public Guid guidItem;
            public IntPtr hBalloonIcon;
        }

        [DllImport("shell32", CharSet = CharSet.Unicode)] private static extern bool Shell_NotifyIcon(int message, ref NOTIFYICONDATA d);
        [DllImport("user32", CharSet = CharSet.Unicode)] private static extern IntPtr LoadImage(IntPtr inst, IntPtr name, uint type, int cx, int cy, uint flags);
        [DllImport("user32")] private static extern bool DestroyIcon(IntPtr h);

        private NOTIFYICONDATA data;

        public TrayIcon(IntPtr window, string tip)
        {
            // 编译时嵌进程序的图标，系统编号固定是 32512。49 是托盘图标的标准边长。
            int size = Native.GetSystemMetrics(49);
            data = new NOTIFYICONDATA
            {
                cbSize = Marshal.SizeOf(typeof(NOTIFYICONDATA)), hWnd = window, uID = 1,
                // 消息 + 图标 + 提示文字，0x80 表示显示标准的提示文字。
                uFlags = 1 | 2 | 4 | 0x80, uCallbackMessage = CallbackMessage, szTip = tip, uVersion = 4,
                hIcon = LoadImage(Native.GetModuleHandle(null), new IntPtr(32512), 1, size, size, 0),
            };
            Add();
        }

        public void Add()
        {
            Shell_NotifyIcon(0, ref data);
            Shell_NotifyIcon(4, ref data);
        }

        public void Dispose()
        {
            Shell_NotifyIcon(2, ref data);
            DestroyIcon(data.hIcon);
        }
    }
}
