using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;

namespace Toolbox
{
    /// 应用的外壳：不显示的主窗口、托盘图标、设置窗口，以及各个工具的启动和收尾。
    public sealed class ToolboxApp : Application
    {
        public const string WindowName = "Toolbox.Shell";
        public const int ShowMessage = Native.WM_APP + 2, QuitMessage = Native.WM_APP + 3;

        [DllImport("user32", CharSet = CharSet.Unicode)] private static extern bool SetWindowText(IntPtr h, string s);

        private readonly bool background;
        private readonly uint taskbarCreated = Native.RegisterWindowMessage("TaskbarCreated");
        private RawWindow hub;
        private TrayIcon tray;
        private MainWindow main;
        private bool closed;

        public IReadOnlyList<ITool> Tools { get; private set; } = new ITool[0];

        public ToolboxApp(bool background)
        {
            this.background = background;
            ShutdownMode = ShutdownMode.OnExplicitShutdown;
            // 界面代码里没接住的错误只记日志，不让整个 Penknife 退出，否则快捷键会全部失效。
            DispatcherUnhandledException += (s, e) =>
            {
                Log.Info("界面出错：" + e.Exception);
                e.Handled = true;
            };
        }

        protected override void OnStartup(StartupEventArgs e)
        {
            base.OnStartup(e);
            hub = new RawWindow(Native.WS_POPUP, Native.WS_EX_TOOLWINDOW, new RECT(), IntPtr.Zero, OnMessage);
            SetWindowText(hub.Handle, WindowName);
            Shell.Window = HotKeyCenter.Shared.Window = hub.Handle;
            Shell.OpenPage = ShowMain;
            // Penknife 以管理员身份运行时，这两条消息会被系统拦住，放行它们。
            foreach (var m in new[] { taskbarCreated, (uint)ShowMessage, (uint)QuitMessage }) Native.ChangeWindowMessageFilterEx(hub.Handle, m, 1, IntPtr.Zero);

            var watch = Stopwatch.StartNew();
            Tools = CreateTools();
            tray = new TrayIcon(hub.Handle, "Penknife");
            Log.Info($"已启动，准备各个工具用了 {watch.ElapsedMilliseconds} 毫秒");

            // 第一次用、还什么都没设置时，直接把窗口打开。
            var launcher = Tools.OfType<AppLauncherTool>().FirstOrDefault();
            if (!background && launcher?.HasAnyCombo != true) ShowMain(null);
        }

        /// 一个工具启动失败不影响其他工具。
        public static List<ITool> CreateTools()
        {
            var tools = new List<ITool>();
            foreach (var create in new Func<ITool>[]
            {
                () => new AppLauncherTool(), () => new ScreenshotTool(), () => new ClipboardTool(), () => new WindowManagerTool(),
                () => new TextAITool(), () => new InputDevicesTool(), () => new SleepTool(),
            })
            {
                try { tools.Add(create()); }
                catch (Exception e) { Log.Info("有一个工具启动失败：" + e); }
            }
            return tools;
        }

        // MARK: 系统消息

        private IntPtr? OnMessage(uint message, IntPtr w, IntPtr l)
        {
            if (message == taskbarCreated)
            {
                // 资源管理器重启过，托盘图标要重新放上去。
                tray?.Add();
                return IntPtr.Zero;
            }
            switch ((int)message)
            {
                case Native.WM_HOTKEY:
                    HotKeyCenter.Shared.Fire((int)w);
                    return IntPtr.Zero;
                case TrayIcon.CallbackMessage:
                    // 0x400、0x401 是点击和用键盘选中。
                    int action = Native.LoWord(l);
                    if (action == 0x400 || action == 0x401) ShowMain(null);
                    else if (action == Native.WM_CONTEXTMENU) ShowTrayMenu();
                    return IntPtr.Zero;
                case ShowMessage:
                    ShowMain(null);
                    return IntPtr.Zero;
                case QuitMessage:
                    Quit();
                    return IntPtr.Zero;
                case Native.WM_QUERYENDSESSION:
                    // 先让各工具把没存盘的存好。真正的收尾在 OnSessionEnding 和 OnExit。
                    Shell.RaiseMessage((int)message, w, l);
                    return new IntPtr(1);
                case Native.WM_ENDSESSION:
                    if (w != IntPtr.Zero) CleanUp();
                    return IntPtr.Zero;
                case Native.WM_SETTINGCHANGE:
                    Theme.FollowSystem();
                    Shell.RaiseMessage((int)message, w, l);
                    return null;
                case Native.WM_POWERBROADCAST:
                case Native.WM_DISPLAYCHANGE:
                    Shell.RaiseMessage((int)message, w, l);
                    return new IntPtr(1);
            }
            return null;
        }

        // MARK: 托盘菜单

        private void ShowTrayMenu()
        {
            Theme.Load();
            var items = new List<object> { Ui.Item("打开 Penknife…", () => ShowMain(null)) };
            foreach (var tool in Tools)
            {
                try { items.AddRange(tool.TrayItems()); }
                catch (Exception e) { Log.Info($"{tool.Title} 的托盘菜单出错：{e.Message}"); }
            }
            items.Add(new Separator());
            items.Add(Ui.Item("开机时启动", () => AutoStart.Enabled = !AutoStart.Enabled, AutoStart.Enabled));
            items.Add(Ui.Item("退出 Penknife", Quit));

            var menu = Ui.Menu(items);
            menu.Placement = System.Windows.Controls.Primitives.PlacementMode.Mouse;
            menu.Opened += (s, e) =>
            {
                // 菜单窗口要在最前面，点别处时才会自动收起。
                if (PresentationSource.FromVisual(menu) is System.Windows.Interop.HwndSource source) FrontWindow.Activate(source.Handle);
            };
            menu.IsOpen = true;
        }

        // MARK: 主窗口

        private void ShowMain(string toolId)
        {
            if (main == null)
            {
                main = new MainWindow(Tools);
                main.Closed += (s, e) =>
                {
                    main = null;
                    // 窗口关掉后把界面占的内存还给系统，回到只在托盘里待着的状态。
                    Dispatcher.BeginInvoke(new Action(TrimMemory), System.Windows.Threading.DispatcherPriority.ApplicationIdle);
                };
                main.Show();
            }
            if (toolId != null) main.Select(toolId);
            FrontWindow.Activate(new System.Windows.Interop.WindowInteropHelper(main).Handle);
            main.Activate();
        }

        private static void TrimMemory()
        {
            GC.Collect();
            GC.WaitForPendingFinalizers();
            GC.Collect();
            Native.SetProcessWorkingSetSize(Process.GetCurrentProcess().Handle, new IntPtr(-1), new IntPtr(-1));
        }

        // MARK: 退出

        private void Quit()
        {
            CleanUp();
            Shutdown();
        }

        /// 关机、注销时，界面框架会自己结束程序，不经过托盘菜单里的"退出"。
        /// 收尾必须做完：防休眠可能改过电源计划，不恢复的话笔记本合盖会一直不睡。
        protected override void OnSessionEnding(SessionEndingCancelEventArgs e)
        {
            base.OnSessionEnding(e);
            if (!e.Cancel) CleanUp();
        }

        protected override void OnExit(ExitEventArgs e)
        {
            CleanUp();
            base.OnExit(e);
        }

        private void CleanUp()
        {
            if (closed) return;
            closed = true;
            ShortcutRecorder.Shared.Stop();
            main?.Close();
            // 关机时系统给的时间有限，会改系统设置的防休眠最先收尾。
            foreach (var tool in Tools.OrderBy(t => t is SleepTool ? 0 : 1))
            {
                try { tool.Dispose(); }
                catch (Exception e) { Log.Info($"{tool.Title} 收尾出错：{e}"); }
            }
            HotKeyCenter.Shared.Shutdown();
            tray?.Dispose();
        }
    }

    /// 开机时自动启动，只对当前用户生效。
    public static class AutoStart
    {
        private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run", Name = "Penknife", OldName = "Toolbox";
        private static string Command => "\"" + Process.GetCurrentProcess().MainModule.FileName + "\" --background";

        /// 早期叫“工具箱”，开机启动项登记的是旧名字和旧程序。发现它就换成现在的。
        public static void MoveFromOldName()
        {
            try
            {
                using (var key = Registry.CurrentUser.OpenSubKey(RunKey, true))
                {
                    if (!(key?.GetValue(OldName) is string old) || old.IndexOf(@"\Programs\Toolbox\Toolbox.exe", StringComparison.OrdinalIgnoreCase) < 0) return;
                    key.SetValue(Name, Command);
                    key.DeleteValue(OldName, false);
                }
            }
            catch (Exception e) when (e is UnauthorizedAccessException || e is System.Security.SecurityException)
            {
                Log.Info("更换旧的开机启动项失败：" + e.Message);
            }
        }

        public static bool Enabled
        {
            get
            {
                using (var key = Registry.CurrentUser.OpenSubKey(RunKey)) return key?.GetValue(Name) as string == Command;
            }
            set
            {
                try
                {
                    using (var key = Registry.CurrentUser.CreateSubKey(RunKey))
                    {
                        if (value) key.SetValue(Name, Command);
                        else key.DeleteValue(Name, false);
                    }
                }
                catch (Exception e) when (e is UnauthorizedAccessException || e is System.Security.SecurityException)
                {
                    Log.Info("修改开机启动失败：" + e.Message);
                    Toast.Show("没能修改开机启动，可能被安全软件拦住了。", 3);
                }
            }
        }
    }
}
