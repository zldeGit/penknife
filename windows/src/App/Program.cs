using System;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;

[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]
[assembly: System.Reflection.AssemblyTitle("Penknife")]
[assembly: System.Reflection.AssemblyProduct("Penknife")]
[assembly: System.Reflection.AssemblyVersion("0.1.0.0")]

namespace Toolbox
{
    public static class Program
    {
        [DllImport("user32")] private static extern bool AllowSetForegroundWindow(uint pid);

        /// 参数：--background 启动后不打开主窗口（开机启动时用）；--quit 让正在运行的那一份退出。
        [STAThread]
        public static int Main(string[] args)
        {
            // 这几个内部名字沿用早期的，新旧两版才认得出对方，不会同时运行两份。
            using (var only = new Mutex(true, "Local\\Toolbox.SingleInstance", out bool isFirst))
            {
                bool quit = args.Contains("--quit");
                if (!isFirst || quit)
                {
                    var running = Native.FindWindow("Toolbox.RawWindow", ToolboxApp.WindowName);
                    if (running == IntPtr.Zero) return isFirst ? 0 : 1;
                    Native.GetWindowThreadProcessId(running, out uint pid);
                    AllowSetForegroundWindow(pid);
                    Native.PostMessage(running, (uint)(quit ? ToolboxApp.QuitMessage : ToolboxApp.ShowMessage), IntPtr.Zero, IntPtr.Zero);
                    return 0;
                }
                AppDomain.CurrentDomain.UnhandledException += (s, e) => Log.Info("程序崩溃：" + e.ExceptionObject);
                AutoStart.MoveFromOldName();
                new ToolboxApp(args.Contains("--background")).Run();
                return 0;
            }
        }
    }
}
