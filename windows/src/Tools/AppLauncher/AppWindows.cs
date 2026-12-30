using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

namespace Toolbox
{
    /// 一个窗口里，用来判断"它属于哪个应用"的那些信息。
    public sealed class AppWindow
    {
        public IntPtr Handle;
        public string ClassName = "";
        /// 窗口自己声明的应用编号。商店应用的外框窗口、浏览器装的网页应用都靠它认。
        public string AppId = "";
        /// 所在进程的应用编号，只有商店应用才有。
        public string ProcessAppId = "";
        public string ProcessPath = "";
        public string CommandLine = "";
        public bool IsMinimized;
        /// 在另一个虚拟桌面上。
        public bool IsElsewhere;
    }

    public enum AppStep { Launch, Activate, Minimize }

    /// 按下快捷键后该做什么。Windows 是要动的窗口，最上面的排最前。
    public sealed class AppPlan
    {
        public AppStep Step;
        public List<IntPtr> Windows = new List<IntPtr>();
    }

    /// 判断规则。只看传进来的信息，不碰系统，方便单独测试。
    public static class AppRules
    {
        /// realPath 是程序的真实路径：应用登记的路径可能经过目录链接（例如 scoop 装的），和进程报出来的不一样。
        public static bool Owns(AppEntry app, string realPath, AppWindow w)
        {
            if (app.AppId.Length > 0 && (Same(w.AppId, app.AppId) || Same(w.ProcessAppId, app.AppId))) return true;
            // 浏览器装的网页应用和浏览器是同一个程序，靠窗口编号区分开。
            // 其他软件的窗口编号常和开始菜单里登记的对不上，不能一看不同就排除，还要往下按路径认。
            if (IsWebApp(w.AppId)) return false;
            if (IsFileExplorer(app)) return AppEntry.FileName(w.ProcessPath).ToLowerInvariant() == "explorer.exe" && w.ClassName == "CabinetWClass" && w.AppId.Length == 0;
            if (app.Path.Length == 0 || app.Path.StartsWith("::")) return false;

            // 目标是脚本、管理单元（.msc）这类文件时，开窗口的是别的程序，看它的命令行里有没有这个文件。
            if (AppEntry.Extension(app.Path) != ".exe") return Has(w.CommandLine, app.Path);
            if (!SameProgram(app, app.Path, w.ProcessPath) && !SameProgram(app, realPath, w.ProcessPath)) return false;
            return app.StartedProgram != null || !ArgumentsMatter(app.Arguments) || Has(w.CommandLine, app.Arguments);
        }

        /// 路径相同，或者是同一目录树下的同名程序：不少软件把真正的程序放在带版本号的子文件夹里，外面的只负责启动它。
        private static bool SameProgram(AppEntry app, string target, string process)
        {
            if (string.IsNullOrEmpty(target)) return false;
            if (Same(target, process) && app.StartedProgram == null) return true;
            var folder = target.Substring(0, target.LastIndexOf('\\') + 1);
            var name = AppEntry.FileName(app.StartedProgram ?? target);
            return folder.Length > 0 && process.StartsWith(folder, StringComparison.OrdinalIgnoreCase) && Same(AppEntry.FileName(process), name);
        }

        /// 参数是不是决定了"这是哪个应用"。例如 cmd.exe /k 某脚本、pythonw 某程序，不带上参数就会认错成别的窗口；
        /// 而 --proxy-server=…、/7 这类只是开关，用户从别处打开时不会带，不能要求一致。
        public static bool ArgumentsMatter(string arguments)
        {
            if (Regex.IsMatch(arguments, "--app(-id)?=", RegexOptions.IgnoreCase)) return true;
            return Regex.Matches(arguments, "(?:[^\\s\"]|\"[^\"]*\")+").Cast<Match>().Select(m => m.Value.Trim('"'))
                .Any(t => t.Length > 0 && t[0] != '-' && t[0] != '/' && t != "~");
        }

        private static bool Has(string commandLine, string part)
        {
            string Plain(string s) => Regex.Replace(Environment.ExpandEnvironmentVariables(s).Replace("\"", ""), "\\s+", " ").Trim();
            return Plain(commandLine).IndexOf(Plain(part), StringComparison.OrdinalIgnoreCase) >= 0;
        }

        /// Chrome 系的编号带 _crx_；Edge 装的网页应用登记成了商店应用，编号里有感叹号。
        private static bool IsWebApp(string windowAppId) => windowAppId.Contains("_crx_") || windowAppId.Contains("!");

        /// 控制面板等也由 explorer.exe 开窗口，但它们的窗口有自己的编号。
        private static bool IsFileExplorer(AppEntry app) =>
            app.AppId == "Microsoft.Windows.Explorer" || (AppEntry.FileName(app.Path).ToLowerInvariant() == "explorer.exe" && app.Arguments.Length == 0);

        public static bool NeedsCommandLine(AppEntry app) =>
            app.Path.Length > 0 && !app.Path.StartsWith("::") && (AppEntry.Extension(app.Path) != ".exe" || ArgumentsMatter(app.Arguments));

        /// windows 是这个应用的全部窗口，从上到下排；hidden 是上次按快捷键收起的那几个，也从上到下。
        public static AppPlan Decide(IReadOnlyList<AppWindow> windows, IntPtr front, IReadOnlyList<IntPtr> hidden)
        {
            if (windows.Count == 0) return new AppPlan { Step = AppStep.Launch };
            // 别的虚拟桌面上的排在后面：眼前有的先用眼前的，收起时也只收眼前的。
            var open = windows.Where(w => !w.IsMinimized).OrderBy(w => w.IsElsewhere).Select(w => w.Handle).ToList();
            if (open.Contains(front)) return new AppPlan { Step = AppStep.Minimize, Windows = windows.Where(w => !w.IsMinimized && !w.IsElsewhere).Select(w => w.Handle).ToList() };
            if (open.Count > 0) return new AppPlan { Step = AppStep.Activate, Windows = open.Take(1).ToList() };

            var restore = hidden.Where(h => windows.Any(w => w.Handle == h)).ToList();
            // 窗口最小化时会被系统放到最底层，所以全部最小化时，最底下的就是最近收起的那个。
            if (restore.Count == 0) restore.Add(windows[windows.Count - 1].Handle);
            return new AppPlan { Step = AppStep.Activate, Windows = restore };
        }

        private static bool Same(string a, string b) => string.Equals(a, b, StringComparison.OrdinalIgnoreCase);
    }

    /// 查看和操作真实的窗口。
    public static class AppWindows
    {
        /// 这个应用现在开着的普通窗口，从上到下排。
        public static List<AppWindow> Of(AppEntry app)
        {
            bool commandLines = AppRules.NeedsCommandLine(app);
            var realPath = RealPath(app.Path);
            return All(commandLines).Where(w => AppRules.Owns(app, realPath, w)).ToList();
        }

        public static List<AppWindow> All(bool commandLines)
        {
            var handles = new List<IntPtr>();
            Native.EnumWindows((h, l) => { if (IsOrdinary(h)) handles.Add(h); return true; }, IntPtr.Zero);

            var processes = new Dictionary<uint, AppWindow>();
            var result = new List<AppWindow>();
            foreach (var h in handles)
            {
                Native.GetWindowThreadProcessId(h, out uint pid);
                if (!processes.TryGetValue(pid, out var p)) processes[pid] = p = Process(pid, commandLines);
                result.Add(new AppWindow
                {
                    Handle = h, IsElsewhere = Native.IsCloaked(h), ClassName = Native.ClassName(h), AppId = ShellApps.WindowAppId(h), IsMinimized = Native.IsIconic(h),
                    ProcessAppId = p.ProcessAppId, ProcessPath = p.ProcessPath, CommandLine = p.CommandLine,
                });
            }
            return result;
        }

        /// 和任务栏的标准差不多：用户眼里算"一个窗口"的才要。
        private static bool IsOrdinary(IntPtr h)
        {
            if (!Native.IsWindowVisible(h)) return false;
            long style = (long)Native.GetWindowLongPtr(h, Native.GWL_EXSTYLE);
            if ((style & Native.WS_EX_TOOLWINDOW) != 0) return false;
            bool forced = (style & Native.WS_EX_APPWINDOW) != 0;
            if (!forced && ((style & Native.WS_EX_NOACTIVATE) != 0 || Native.GetWindow(h, 4) != IntPtr.Zero)) return false;
            if (!Native.IsIconic(h) && (!Native.GetWindowRect(h, out var r) || r.IsEmpty)) return false;
            // 被系统藏起来的有两种：后台的商店应用，不算；在别的虚拟桌面上的，算。
            if (Native.IsCloaked(h) && !IsOnOtherDesktop(h)) return false;
            // 桌面和任务栏也是 explorer 的窗口。
            var name = Native.ClassName(h);
            return name != "Progman" && name != "WorkerW" && name != "Shell_TrayWnd" && name != "Shell_SecondaryTrayWnd";
        }

        [ComImport, Guid("a5cd92ff-29be-454c-8d04-d82879fb3f1b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IVirtualDesktopManager { [PreserveSig] int IsWindowOnCurrentVirtualDesktop(IntPtr h, out int current); }
        [ComImport, Guid("aa509086-5ca9-4c25-8f95-589d3c07b48a")] private class VirtualDesktopManager { }

        private static bool IsOnOtherDesktop(IntPtr h)
        {
            try { return ((IVirtualDesktopManager)new VirtualDesktopManager()).IsWindowOnCurrentVirtualDesktop(h, out int current) == 0 && current == 0; }
            catch (COMException) { return false; }
        }

        private static AppWindow Process(uint pid, bool commandLine)
        {
            var info = new AppWindow();
            var p = Native.OpenProcess(0x1000, false, pid);
            if (p == IntPtr.Zero) return info;
            try
            {
                var s = new StringBuilder(1024);
                int n = s.Capacity;
                if (Native.QueryFullProcessImageName(p, 0, s, ref n)) info.ProcessPath = s.ToString();
                n = s.Capacity;
                if (Native.GetApplicationUserModelId(p, ref n, s) == 0) info.ProcessAppId = s.ToString();
                if (commandLine) info.CommandLine = CommandLineOf(p);
            }
            finally { Native.CloseHandle(p); }
            return info;
        }

        private static string CommandLineOf(IntPtr process)
        {
            // 命令行最长 32767 个字，前面还有 16 个字节的开头。
            const int size = 66000;
            var buffer = Marshal.AllocHGlobal(size);
            try
            {
                if (NtQueryInformationProcess(process, 60, buffer, size, out _) != 0) return "";
                return Marshal.PtrToStringUni(Marshal.ReadIntPtr(buffer, 8), (ushort)Marshal.ReadInt16(buffer) / 2);
            }
            finally { Marshal.FreeHGlobal(buffer); }
        }

        /// 把路径里的目录链接换成真正的位置；文件不存在或打不开时原样返回。
        public static string RealPath(string path)
        {
            if (path.Length == 0 || path.StartsWith("::")) return path;
            // 网络位置断开时，打开文件要等十几秒，界面会跟着卡住。4 是网络盘。
            if (path.StartsWith(@"\\") || path.Length > 2 && path[1] == ':' && GetDriveType(path.Substring(0, 3)) == 4) return path;
            var file = CreateFile(path, 0, 7, IntPtr.Zero, 3, 0, IntPtr.Zero);
            if (file == new IntPtr(-1)) return path;
            try
            {
                var s = new StringBuilder(1024);
                uint n = GetFinalPathNameByHandle(file, s, s.Capacity, 0);
                if (n == 0 || n >= s.Capacity) return path;
                var real = s.ToString();
                return real.StartsWith(@"\\?\UNC\") ? @"\\" + real.Substring(8) : real.StartsWith(@"\\?\") ? real.Substring(4) : real;
            }
            finally { Native.CloseHandle(file); }
        }

        /// 这个应用的窗口里，用户正在用的是哪一个；没有返回空。最前面的如果是"另存为"这类对话框，算作它的主窗口。
        /// 有的软件主窗口另有一个隐藏的"主人"，所以两边都换算成最顶层的主人再比。
        public static IntPtr Front(IReadOnlyList<AppWindow> windows)
        {
            var h = Native.GetForegroundWindow();
            if (h == IntPtr.Zero) return h;
            if (windows.Any(w => w.Handle == h)) return h;
            var owner = Native.GetAncestor(h, 3);
            return windows.Select(w => w.Handle).FirstOrDefault(w => w == owner || Native.GetAncestor(w, 3) == owner);
        }

        /// 收起一组窗口（从上到下排）。返回最上面那个有没有收成：对方以管理员身份运行时系统不让动。
        public static bool Minimize(IReadOnlyList<IntPtr> windows)
        {
            // 最上面的最后收：先收它的话，系统会把焦点交给下一个窗口，那一个又马上要收，焦点跳来跳去。
            for (int i = windows.Count - 1; i > 0; i--) Native.ShowWindowAsync(windows[i], 7);
            return Native.ShowWindowAsync(windows[0], Native.SW_MINIMIZE);
        }

        /// 把一组窗口（从上到下排）放到最前面，最小化的先还原。
        public static void Show(IReadOnlyList<IntPtr> windows)
        {
            // 从最下面的开始还原，最后一个就在最上面，次序和收起前一样。
            for (int i = windows.Count - 1; i > 0; i--) Native.ShowWindowAsync(windows[i], Native.SW_RESTORE);
            // 正弹着"另存为"这类对话框时，主窗口是禁用的，切到它上面键盘没有反应，要切到对话框。
            var popup = GetLastActivePopup(windows[0]);
            FrontWindow.Activate(popup != windows[0] && Native.IsWindowVisible(popup) && IsWindowEnabled(popup) && !IsWindowEnabled(windows[0]) ? popup : windows[0]);
        }

        [DllImport("user32")] private static extern IntPtr GetLastActivePopup(IntPtr h);
        [DllImport("user32")] private static extern bool IsWindowEnabled(IntPtr h);
        [DllImport("kernel32", CharSet = CharSet.Unicode)] private static extern uint GetDriveType(string root);

        [DllImport("ntdll")] private static extern int NtQueryInformationProcess(IntPtr p, int kind, IntPtr buffer, int size, out int needed);
        [DllImport("kernel32", CharSet = CharSet.Unicode)]
        private static extern IntPtr CreateFile(string path, uint access, uint share, IntPtr security, uint creation, uint flags, IntPtr template);
        [DllImport("kernel32", CharSet = CharSet.Unicode)] private static extern uint GetFinalPathNameByHandle(IntPtr file, StringBuilder path, int size, uint flags);
    }
}
