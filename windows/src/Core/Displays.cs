using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace Toolbox
{
    /// 一块显示器。所有坐标都是真实像素，原点在主显示器左上角。
    public sealed class Display
    {
        public IntPtr Handle;
        public RECT Bounds;
        /// 去掉任务栏之后能用的区域。
        public RECT Work;
        /// 缩放比例，例如 200% 缩放时是 2。
        public double Scale = 1;
        public bool IsPrimary;
    }

    public static class Displays
    {
        public static List<Display> All()
        {
            var list = new List<Display>();
            Native.EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (IntPtr m, IntPtr dc, ref RECT r, IntPtr d) =>
            {
                list.Add(Describe(m));
                return true;
            }, IntPtr.Zero);
            return list;
        }

        public static Display AtCursor()
        {
            Native.GetCursorPos(out var p);
            return Describe(Native.MonitorFromPoint(p, 2));
        }

        public static Display ForRect(RECT r) => Describe(Native.MonitorFromRect(ref r, 2));

        private static Display Describe(IntPtr m)
        {
            var info = new Native.MONITORINFO { cbSize = Marshal.SizeOf(typeof(Native.MONITORINFO)) };
            Native.GetMonitorInfo(m, ref info);
            double scale = Native.GetDpiForMonitor(m, 0, out uint x, out _) == 0 ? x / 96.0 : 1;
            return new Display { Handle = m, Bounds = info.rcMonitor, Work = info.rcWork, Scale = scale, IsPrimary = (info.dwFlags & 1) != 0 };
        }
    }
}
