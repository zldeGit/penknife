using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace Toolbox
{
    /// 直接用系统接口建的窗口。用在两种地方：只为收消息、不显示的窗口；以及要求响应极快的截图选框和点击光圈。
    public class RawWindow : IDisposable
    {
        private const string ClassNameText = "Toolbox.RawWindow";
        private static readonly Dictionary<IntPtr, RawWindow> live = new Dictionary<IntPtr, RawWindow>();
        // 系统只记住函数地址，这里必须一直持有，否则会被回收。
        private static readonly Native.WndProc proc = Dispatch;
        private static bool registered;
        [ThreadStatic] private static RawWindow creating;

        public IntPtr Handle { get; private set; }

        /// 返回非空表示这条消息已经处理完，返回值交给系统。
        public Func<uint, IntPtr, IntPtr, IntPtr?> OnMessage;

        public RawWindow(int style, int exStyle, RECT bounds, IntPtr parent, Func<uint, IntPtr, IntPtr, IntPtr?> onMessage = null)
        {
            OnMessage = onMessage;
            var instance = Native.GetModuleHandle(null);
            lock (live)
            {
                if (!registered)
                {
                    var c = new Native.WNDCLASSEX
                    {
                        cbSize = Marshal.SizeOf(typeof(Native.WNDCLASSEX)),
                        lpfnWndProc = Marshal.GetFunctionPointerForDelegate(proc),
                        hInstance = instance,
                        lpszClassName = ClassNameText,
                    };
                    Native.RegisterClassEx(ref c);
                    registered = true;
                }
            }
            creating = this;
            Handle = Native.CreateWindowEx(exStyle, ClassNameText, "", style, bounds.Left, bounds.Top, bounds.Width, bounds.Height,
                parent, IntPtr.Zero, instance, IntPtr.Zero);
            creating = null;
            if (Handle == IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        }

        /// 只收消息、永远不显示的窗口。
        public static RawWindow MessageOnly(Func<uint, IntPtr, IntPtr, IntPtr?> onMessage) =>
            new RawWindow(0, 0, new RECT(), Native.HWND_MESSAGE, onMessage);

        private static IntPtr Dispatch(IntPtr h, uint msg, IntPtr w, IntPtr l)
        {
            RawWindow window;
            lock (live)
            {
                if (!live.TryGetValue(h, out window) && creating != null)
                {
                    window = creating;
                    window.Handle = h;
                    live[h] = window;
                }
            }
            if (window != null)
            {
                try
                {
                    var result = window.OnMessage?.Invoke(msg, w, l);
                    if (result != null) return result.Value;
                }
                catch (Exception e) { Log.Info("处理窗口消息出错：" + e); }
            }
            return Native.DefWindowProc(h, msg, w, l);
        }

        public void Dispose()
        {
            if (Handle == IntPtr.Zero) return;
            var h = Handle;
            Handle = IntPtr.Zero;
            OnMessage = null;
            Native.DestroyWindow(h);
            lock (live) live.Remove(h);
        }
    }

    /// 一条自带消息循环的后台线程。键盘鼠标监听放在这里，界面忙的时候也不会拖慢全系统的输入。
    public sealed class MessageThread
    {
        private readonly uint threadId;
        private readonly System.Threading.Thread thread;

        /// setUp 和 tearDown 都在这条线程上执行。setUp 抛出的异常会原样抛给调用方。
        public MessageThread(string name, Action setUp, Action tearDown)
        {
            uint id = 0;
            Exception failure = null;
            using (var ready = new System.Threading.ManualResetEventSlim())
            {
                thread = new System.Threading.Thread(() =>
                {
                    id = Native.GetCurrentThreadId();
                    // 先建好消息队列，之后发给它的退出消息才不会丢。
                    Native.PeekMessage(out _, IntPtr.Zero, 0, 0, 0);
                    try { setUp(); }
                    catch (Exception e) { failure = e; }
                    ready.Set();
                    if (failure != null) return;
                    while (Native.GetMessage(out var m, IntPtr.Zero, 0, 0) > 0)
                    {
                        Native.TranslateMessage(ref m);
                        Native.DispatchMessage(ref m);
                    }
                    try { tearDown?.Invoke(); }
                    catch (Exception e) { Log.Info(name + " 收尾出错：" + e.Message); }
                });
                thread.Name = name;
                thread.IsBackground = true;
                thread.Priority = System.Threading.ThreadPriority.Highest;
                thread.SetApartmentState(System.Threading.ApartmentState.STA);
                thread.Start();
                ready.Wait();
            }
            if (failure != null) throw failure;
            threadId = id;
        }

        public void Stop()
        {
            Native.PostThreadMessage(threadId, Native.WM_QUIT, IntPtr.Zero, IntPtr.Zero);
            if (thread != System.Threading.Thread.CurrentThread) thread.Join(1000);
        }
    }
}
