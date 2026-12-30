using System;
using System.Runtime.InteropServices;
using System.Text;

namespace Toolbox
{
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT
    {
        public int Left, Top, Right, Bottom;
        public RECT(int l, int t, int r, int b) { Left = l; Top = t; Right = r; Bottom = b; }
        public int Width => Right - Left;
        public int Height => Bottom - Top;
        public bool IsEmpty => Right <= Left || Bottom <= Top;
        public long Area => IsEmpty ? 0 : (long)Width * Height;
        public bool Contains(int x, int y) => x >= Left && x < Right && y >= Top && y < Bottom;
        public RECT Offset(int dx, int dy) => new RECT(Left + dx, Top + dy, Right + dx, Bottom + dy);
        public RECT Inflate(int d) => new RECT(Left - d, Top - d, Right + d, Bottom + d);
        public RECT Intersect(RECT o)
        {
            var r = new RECT(Math.Max(Left, o.Left), Math.Max(Top, o.Top), Math.Min(Right, o.Right), Math.Min(Bottom, o.Bottom));
            return r.IsEmpty ? new RECT() : r;
        }
        public bool Same(RECT o) => Left == o.Left && Top == o.Top && Right == o.Right && Bottom == o.Bottom;
        public override string ToString() => $"({Left},{Top}) {Width}×{Height}";
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X, Y; public POINT(int x, int y) { X = x; Y = y; } }

    [StructLayout(LayoutKind.Sequential)]
    public struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam, lParam; public uint time; public POINT pt; }

    /// 系统接口的声明，全部集中在这里。
    public static class Native
    {
        public delegate IntPtr WndProc(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);
        public delegate IntPtr HookProc(int code, IntPtr wParam, IntPtr lParam);
        public delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr lParam);
        public delegate bool MonitorEnumProc(IntPtr monitor, IntPtr hdc, ref RECT rect, IntPtr data);

        // MARK: 消息
        public const int WM_DESTROY = 0x0002, WM_PAINT = 0x000F, WM_ERASEBKGND = 0x0014, WM_SETTINGCHANGE = 0x001A,
            WM_SETCURSOR = 0x0020, WM_MOUSEACTIVATE = 0x0021, WM_INPUT = 0x00FF, WM_KEYDOWN = 0x0100, WM_KEYUP = 0x0101,
            WM_SYSKEYDOWN = 0x0104, WM_SYSKEYUP = 0x0105, WM_MOUSEMOVE = 0x0200, WM_LBUTTONDOWN = 0x0201,
            WM_LBUTTONUP = 0x0202, WM_RBUTTONDOWN = 0x0204, WM_RBUTTONUP = 0x0205, WM_MOUSEWHEEL = 0x020A,
            WM_MOUSEHWHEEL = 0x020E, WM_CAPTURECHANGED = 0x0215, WM_POWERBROADCAST = 0x0218, WM_HOTKEY = 0x0312,
            WM_CLIPBOARDUPDATE = 0x031D, WM_QUIT = 0x0012, WM_CONTEXTMENU = 0x007B, WM_LBUTTONDBLCLK = 0x0203,
            WM_QUERYENDSESSION = 0x0011, WM_ENDSESSION = 0x0016, WM_DISPLAYCHANGE = 0x007E, WM_APP = 0x8000;

        public const int WS_POPUP = unchecked((int)0x80000000), WS_VISIBLE = 0x10000000, WS_THICKFRAME = 0x00040000,
            WS_CAPTION = 0x00C00000, WS_MAXIMIZEBOX = 0x00010000, WS_CHILD = 0x40000000;
        public const int WS_EX_TOPMOST = 0x8, WS_EX_TRANSPARENT = 0x20, WS_EX_TOOLWINDOW = 0x80, WS_EX_APPWINDOW = 0x40000,
            WS_EX_LAYERED = 0x80000, WS_EX_NOACTIVATE = 0x08000000;
        public const int GWL_STYLE = -16, GWL_EXSTYLE = -20;
        public const int SW_HIDE = 0, SW_SHOWNORMAL = 1, SW_MAXIMIZE = 3, SW_SHOWNOACTIVATE = 4, SW_MINIMIZE = 6, SW_SHOWNA = 8, SW_RESTORE = 9;
        public const uint SWP_NOSIZE = 1, SWP_NOMOVE = 2, SWP_NOZORDER = 4, SWP_NOACTIVATE = 0x10, SWP_FRAMECHANGED = 0x20, SWP_SHOWWINDOW = 0x40, SWP_ASYNCWINDOWPOS = 0x4000;
        public static readonly IntPtr HWND_TOPMOST = new IntPtr(-1), HWND_MESSAGE = new IntPtr(-3);

        // MARK: 窗口
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        public struct WNDCLASSEX
        {
            public int cbSize, style;
            public IntPtr lpfnWndProc;
            public int cbClsExtra, cbWndExtra;
            public IntPtr hInstance, hIcon, hCursor, hbrBackground;
            public string lpszMenuName, lpszClassName;
            public IntPtr hIconSm;
        }

        [DllImport("user32", CharSet = CharSet.Unicode, SetLastError = true)] public static extern ushort RegisterClassEx(ref WNDCLASSEX c);
        [DllImport("user32", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern IntPtr CreateWindowEx(int ex, string cls, string name, int style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr param);
        [DllImport("user32", CharSet = CharSet.Unicode)] public static extern IntPtr DefWindowProc(IntPtr h, uint m, IntPtr w, IntPtr l);
        [DllImport("user32")] public static extern bool DestroyWindow(IntPtr h);
        [DllImport("user32")] public static extern bool ShowWindow(IntPtr h, int cmd);
        [DllImport("user32")] public static extern bool ShowWindowAsync(IntPtr h, int cmd);
        [DllImport("user32", SetLastError = true)] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hh, uint flags);
        [DllImport("user32")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
        [DllImport("user32")] public static extern bool IsWindow(IntPtr h);
        [DllImport("user32")] public static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32")] public static extern bool IsIconic(IntPtr h);
        [DllImport("user32")] public static extern bool IsZoomed(IntPtr h);
        [DllImport("user32")] public static extern bool IsHungAppWindow(IntPtr h);
        [DllImport("user32")] public static extern IntPtr GetForegroundWindow();
        [DllImport("user32")] public static extern bool SetForegroundWindow(IntPtr h);
        [DllImport("user32")] public static extern bool BringWindowToTop(IntPtr h);
        [DllImport("user32")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
        [DllImport("user32")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
        [DllImport("user32", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
        [DllImport("user32", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string name);
        [DllImport("user32", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string name);
        [DllImport("user32")] public static extern bool EnumWindows(EnumWindowsProc p, IntPtr l);
        [DllImport("user32")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
        [DllImport("user32")] public static extern IntPtr GetAncestor(IntPtr h, uint flags);
        [DllImport("user32", EntryPoint = "GetWindowLongPtrW")] public static extern IntPtr GetWindowLongPtr(IntPtr h, int i);
        [DllImport("user32", EntryPoint = "SetWindowLongPtrW")] public static extern IntPtr SetWindowLongPtr(IntPtr h, int i, IntPtr v);
        [DllImport("user32")] public static extern bool SetLayeredWindowAttributes(IntPtr h, uint key, byte alpha, uint flags);
        [DllImport("user32")] public static extern bool GetLayeredWindowAttributes(IntPtr h, out uint key, out byte alpha, out uint flags);
        [DllImport("user32", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
        [DllImport("user32", CharSet = CharSet.Unicode, SetLastError = true)] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
        [DllImport("user32")] public static extern bool PostThreadMessage(uint tid, uint m, IntPtr w, IntPtr l);
        [DllImport("user32")] public static extern int GetMessage(out MSG m, IntPtr h, uint a, uint b);
        [DllImport("user32")] public static extern bool PeekMessage(out MSG m, IntPtr h, uint a, uint b, uint remove);
        [DllImport("user32")] public static extern bool TranslateMessage(ref MSG m);
        [DllImport("user32", CharSet = CharSet.Unicode)] public static extern IntPtr DispatchMessage(ref MSG m);
        [DllImport("user32", CharSet = CharSet.Unicode)] public static extern uint RegisterWindowMessage(string s);
        [DllImport("user32")] public static extern IntPtr SetCapture(IntPtr h);
        [DllImport("user32")] public static extern bool ReleaseCapture();
        [DllImport("user32")] public static extern bool GetCursorPos(out POINT p);
        [DllImport("user32")] public static extern IntPtr LoadCursor(IntPtr inst, IntPtr id);
        [DllImport("user32")] public static extern IntPtr SetCursor(IntPtr c);
        [DllImport("user32")] public static extern bool SystemParametersInfo(uint a, uint b, ref int v, uint f);
        [DllImport("user32")] public static extern int GetSystemMetrics(int i);
        [DllImport("user32")] public static extern bool ChangeWindowMessageFilterEx(IntPtr h, uint msg, uint action, IntPtr p);
        [DllImport("kernel32")] public static extern uint GetCurrentThreadId();
        [DllImport("kernel32", CharSet = CharSet.Unicode)] public static extern IntPtr GetModuleHandle(string n);

        // MARK: 显示器
        [StructLayout(LayoutKind.Sequential)]
        public struct MONITORINFO { public int cbSize; public RECT rcMonitor, rcWork; public uint dwFlags; }
        [DllImport("user32")] public static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc p, IntPtr data);
        [DllImport("user32")] public static extern bool GetMonitorInfo(IntPtr m, ref MONITORINFO i);
        [DllImport("user32")] public static extern IntPtr MonitorFromPoint(POINT p, uint f);
        [DllImport("user32")] public static extern IntPtr MonitorFromRect(ref RECT r, uint f);
        [DllImport("user32")] public static extern IntPtr MonitorFromWindow(IntPtr h, uint f);
        [DllImport("shcore")] public static extern int GetDpiForMonitor(IntPtr m, int type, out uint x, out uint y);

        // MARK: 快捷键和输入
        [DllImport("user32", SetLastError = true)] public static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint vk);
        [DllImport("user32")] public static extern bool UnregisterHotKey(IntPtr h, int id);
        [DllImport("user32", SetLastError = true)] public static extern IntPtr SetWindowsHookEx(int id, HookProc p, IntPtr mod, uint tid);
        [DllImport("user32")] public static extern bool UnhookWindowsHookEx(IntPtr h);
        [DllImport("user32")] public static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
        [DllImport("user32")] public static extern short GetAsyncKeyState(int vk);
        [DllImport("user32")] public static extern uint MapVirtualKey(uint code, uint type);

        [StructLayout(LayoutKind.Sequential)]
        public struct KBDLLHOOKSTRUCT { public uint vkCode, scanCode, flags, time; public UIntPtr dwExtraInfo; }
        [StructLayout(LayoutKind.Sequential)]
        public struct MSLLHOOKSTRUCT { public POINT pt; public uint mouseData, flags, time; public UIntPtr dwExtraInfo; }

        [StructLayout(LayoutKind.Sequential)]
        public struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public UIntPtr dwExtraInfo; }
        [StructLayout(LayoutKind.Sequential)]
        public struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public UIntPtr dwExtraInfo; }
        [StructLayout(LayoutKind.Explicit)]
        public struct INPUTUNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
        [StructLayout(LayoutKind.Sequential)]
        public struct INPUT { public uint type; public INPUTUNION u; }
        [DllImport("user32", SetLastError = true)] public static extern uint SendInput(uint n, INPUT[] inputs, int size);

        [StructLayout(LayoutKind.Sequential)]
        public struct RAWINPUTDEVICE { public ushort usUsagePage, usUsage; public uint dwFlags; public IntPtr hwndTarget; }
        [DllImport("user32", SetLastError = true)] public static extern bool RegisterRawInputDevices(RAWINPUTDEVICE[] d, uint n, uint size);
        [DllImport("user32")] public static extern uint GetRawInputData(IntPtr raw, uint cmd, IntPtr data, ref uint size, uint header);

        // MARK: 剪贴板
        [DllImport("user32", SetLastError = true)] public static extern bool OpenClipboard(IntPtr h);
        [DllImport("user32")] public static extern bool CloseClipboard();
        [DllImport("user32")] public static extern bool EmptyClipboard();
        [DllImport("user32")] public static extern IntPtr GetClipboardData(uint f);
        [DllImport("user32", SetLastError = true)] public static extern IntPtr SetClipboardData(uint f, IntPtr h);
        [DllImport("user32")] public static extern uint EnumClipboardFormats(uint f);
        [DllImport("user32")] public static extern bool IsClipboardFormatAvailable(uint f);
        [DllImport("user32", CharSet = CharSet.Unicode)] public static extern uint RegisterClipboardFormat(string s);
        [DllImport("user32")] public static extern uint GetClipboardSequenceNumber();
        [DllImport("user32")] public static extern bool AddClipboardFormatListener(IntPtr h);
        [DllImport("user32")] public static extern bool RemoveClipboardFormatListener(IntPtr h);
        [DllImport("kernel32")] public static extern IntPtr GlobalAlloc(uint f, UIntPtr n);
        [DllImport("kernel32")] public static extern IntPtr GlobalLock(IntPtr h);
        [DllImport("kernel32")] public static extern bool GlobalUnlock(IntPtr h);
        [DllImport("kernel32")] public static extern UIntPtr GlobalSize(IntPtr h);
        [DllImport("kernel32")] public static extern IntPtr GlobalFree(IntPtr h);

        // MARK: 绘图
        [StructLayout(LayoutKind.Sequential)]
        public struct BITMAPINFOHEADER
        {
            public int biSize, biWidth, biHeight;
            public short biPlanes, biBitCount;
            public int biCompression, biSizeImage, biXPelsPerMeter, biYPelsPerMeter, biClrUsed, biClrImportant;
        }
        [StructLayout(LayoutKind.Sequential)]
        public struct PAINTSTRUCT
        {
            public IntPtr hdc; public bool fErase; public RECT rcPaint; public bool fRestore, fIncUpdate;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] rgbReserved;
        }
        [StructLayout(LayoutKind.Sequential)] public struct BLENDFUNCTION { public byte BlendOp, BlendFlags, SourceConstantAlpha, AlphaFormat; }
        [StructLayout(LayoutKind.Sequential)] public struct SIZE { public int cx, cy; public SIZE(int x, int y) { cx = x; cy = y; } }

        [DllImport("user32")] public static extern IntPtr GetDC(IntPtr h);
        [DllImport("user32")] public static extern int ReleaseDC(IntPtr h, IntPtr dc);
        [DllImport("user32")] public static extern IntPtr BeginPaint(IntPtr h, out PAINTSTRUCT p);
        [DllImport("user32")] public static extern bool EndPaint(IntPtr h, ref PAINTSTRUCT p);
        [DllImport("user32")] public static extern int FillRect(IntPtr dc, ref RECT r, IntPtr brush);
        [DllImport("user32", CharSet = CharSet.Unicode)] public static extern int DrawText(IntPtr dc, string s, int n, ref RECT r, uint f);
        [DllImport("user32")] public static extern bool UpdateLayeredWindow(IntPtr h, IntPtr dst, ref POINT pos, ref SIZE size, IntPtr src, ref POINT srcPos, uint key, ref BLENDFUNCTION b, uint f);
        [DllImport("gdi32")] public static extern IntPtr CreateCompatibleDC(IntPtr dc);
        [DllImport("gdi32")] public static extern bool DeleteDC(IntPtr dc);
        [DllImport("gdi32", SetLastError = true)] public static extern IntPtr CreateDIBSection(IntPtr dc, ref BITMAPINFOHEADER h, uint usage, out IntPtr bits, IntPtr sec, uint off);
        [DllImport("gdi32")] public static extern IntPtr SelectObject(IntPtr dc, IntPtr o);
        [DllImport("gdi32")] public static extern bool DeleteObject(IntPtr o);
        [DllImport("gdi32", SetLastError = true)] public static extern bool BitBlt(IntPtr d, int x, int y, int w, int h, IntPtr s, int sx, int sy, uint rop);
        [DllImport("msimg32")] public static extern bool AlphaBlend(IntPtr d, int x, int y, int w, int h, IntPtr s, int sx, int sy, int sw, int sh, BLENDFUNCTION b);
        [DllImport("gdi32")] public static extern IntPtr CreateSolidBrush(uint c);
        [DllImport("gdi32")] public static extern IntPtr CreateRectRgn(int l, int t, int r, int b);
        [DllImport("gdi32")] public static extern int CombineRgn(IntPtr d, IntPtr a, IntPtr b, int mode);
        [DllImport("gdi32")] public static extern int SelectClipRgn(IntPtr dc, IntPtr r);
        [DllImport("gdi32")] public static extern int GetRgnBox(IntPtr r, out RECT box);
        [DllImport("gdi32", CharSet = CharSet.Unicode)]
        public static extern IntPtr CreateFont(int h, int w, int esc, int ori, int weight, uint i, uint u, uint s, uint cs, uint op, uint cp, uint q, uint pf, string face);
        [DllImport("gdi32")] public static extern uint SetTextColor(IntPtr dc, uint c);
        [DllImport("gdi32")] public static extern int SetBkMode(IntPtr dc, int m);
        [DllImport("gdi32")] public static extern bool GdiFlush();
        [DllImport("dwmapi")] public static extern int DwmFlush();
        [DllImport("dwmapi")] public static extern int DwmGetWindowAttribute(IntPtr h, int a, out RECT r, int size);
        [DllImport("dwmapi")] public static extern int DwmGetWindowAttribute(IntPtr h, int a, out int v, int size);
        [DllImport("dwmapi")] public static extern int DwmSetWindowAttribute(IntPtr h, int a, ref int v, int size);
        [StructLayout(LayoutKind.Sequential)] public struct MARGINS { public int l, r, t, b; }
        [DllImport("dwmapi")] public static extern int DwmExtendFrameIntoClientArea(IntPtr h, ref MARGINS m);

        // MARK: 进程
        [DllImport("kernel32")] public static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
        [DllImport("kernel32")] public static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32", CharSet = CharSet.Unicode)] public static extern bool QueryFullProcessImageName(IntPtr p, uint f, StringBuilder s, ref int n);
        [DllImport("kernel32", CharSet = CharSet.Unicode)] public static extern int GetApplicationUserModelId(IntPtr p, ref int n, StringBuilder s);
        [DllImport("kernel32")] public static extern bool SetProcessWorkingSetSize(IntPtr p, IntPtr min, IntPtr max);

        // MARK: 小工具
        public static string ClassName(IntPtr h)
        {
            var s = new StringBuilder(256);
            GetClassName(h, s, 256);
            return s.ToString();
        }

        /// 某个进程的程序文件路径。对方权限更高时也能查到；查不到返回空字符串。
        public static string ProcessPath(uint pid)
        {
            var p = OpenProcess(0x1000, false, pid);
            if (p == IntPtr.Zero) return "";
            try
            {
                var s = new StringBuilder(1024);
                int n = s.Capacity;
                return QueryFullProcessImageName(p, 0, s, ref n) ? s.ToString() : "";
            }
            finally { CloseHandle(p); }
        }

        /// 窗口实际看得见的边界。系统给的窗口矩形在左、右、下三边各多出几个像素的透明边，这里去掉。
        public static RECT VisibleBounds(IntPtr h)
        {
            if (DwmGetWindowAttribute(h, 9, out RECT r, 16) == 0 && !r.IsEmpty) return r;
            GetWindowRect(h, out r);
            return r;
        }

        /// 窗口是否被系统"藏"起来了（例如在另一个虚拟桌面上，或后台的商店应用）。
        public static bool IsCloaked(IntPtr h) => DwmGetWindowAttribute(h, 14, out int v, 4) == 0 && v != 0;

        public static bool IsKeyDown(int vk) => (GetAsyncKeyState(vk) & 0x8000) != 0;
        public static int LoWord(IntPtr v) => unchecked((short)(long)v);
        public static int HiWord(IntPtr v) => unchecked((short)((long)v >> 16));
    }
}
