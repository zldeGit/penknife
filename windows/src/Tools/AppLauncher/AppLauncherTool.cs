using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Threading;

namespace Toolbox
{
    /// 快捷键打开应用：应用没开就启动，开着就切到最前面，已经在最前面就收起。
    public sealed class AppLauncherTool : ITool
    {
        private const string FileName = "app-launcher.json";

        public string Id => "appLauncher";
        public string Title => "快捷键打开应用";
        public string IconGlyph => Glyphs.Keyboard;
        public IEnumerable<object> TrayItems() => new object[0];
        public FrameworkElement CreatePage() => new AppLauncherPage(this);

        /// 全部应用，按名称排序。第一次打开设置页之前，只有存过盘的那几个：平时用不到完整列表，不扫描。
        public IReadOnlyList<AppEntry> Entries { get; private set; }
        public bool HasScanned { get; private set; }
        /// 设了快捷键、但电脑上已经找不到的应用。
        public ISet<string> Missing { get; private set; } = new HashSet<string>();
        public event Action Changed;

        /// 有没有任何一个应用设了快捷键。
        public bool HasAnyCombo => Entries.Any(e => e.Combo != null);

        private readonly Dispatcher dispatcher = Dispatcher.CurrentDispatcher;
        private readonly Dictionary<string, HotKeyCenter.Registration> registrations = new Dictionary<string, HotKeyCenter.Registration>();
        /// 每个应用上次被快捷键收起的窗口，从上到下排。
        private readonly Dictionary<string, List<IntPtr>> hidden = new Dictionary<string, List<IntPtr>>();
        private string saved;
        private bool scanning, disposed;

        public AppLauncherTool()
        {
            var loaded = (SettingsFile.Load(FileName) as List<object> ?? new List<object>()).Select(AppEntry.FromJson).Where(e => e != null);
            Entries = AppList.Merge(new AppEntry[0], loaded);
            saved = Json.Write(ToSave());
            SyncRegistrations();
        }

        public void Dispose()
        {
            disposed = true;
            foreach (var r in registrations.Values) HotKeyCenter.Shared.Unregister(r);
            registrations.Clear();
        }

        // MARK: 应用列表

        /// 在后台重新扫描。每次打开设置页时调用，新装的应用会自动出现。
        public void Refresh()
        {
            if (scanning) return;
            scanning = true;
            var keep = Entries.Where(e => e.Combo != null || e.IsManual).ToList();
            ShellApps.RunInBackground("扫描应用", () =>
            {
                List<AppEntry> found = null;
                var missing = new HashSet<string>();
                try
                {
                    found = AppList.Tidy(ShellApps.Enumerate());
                    foreach (var e in keep)
                        if (!(e.AppId.Length > 0 && ShellApps.Exists(e.AppId)) && !File.Exists(e.Path)) missing.Add(e.Id);
                }
                finally { dispatcher.BeginInvoke(new Action(() => Finish(found, missing))); }
            });
        }

        private async void Finish(List<AppEntry> found, HashSet<string> missing)
        {
            // 用户正在录快捷键时先等着：刷新列表会重建那一行，录制就断了。
            while (!disposed && ShortcutRecorder.Shared.Owner != null) await System.Threading.Tasks.Task.Delay(200);
            scanning = false;
            if (disposed) return;
            var before = HasScanned ? Describe() : null;
            HasScanned = true;
            Missing = missing;
            // 扫描失败时 found 是空的，原来的列表继续用。
            if (found != null) Entries = AppList.Merge(found, Entries);
            SyncRegistrations();
            Save();
            // 没有变化就不惊动界面，免得打断正在进行的操作。
            if (before != Describe()) Changed?.Invoke();
        }

        private string Describe() => Json.Write(Entries.Select(e => e.ToJson()).ToList()) + string.Join("\n", Missing);

        /// 给某个应用设快捷键；传 null 是清掉。
        public void SetCombo(string id, ShortcutBindings combo)
        {
            var entry = Entries.FirstOrDefault(e => e.Id == id);
            if (entry == null) return;
            entry.Combo = combo;
            Register(entry);
            Save();
            Changed?.Invoke();
        }

        /// 添加开始菜单里没有的程序。列表里已经有同一个程序时直接返回那一项。
        public AppEntry AddProgram(string path)
        {
            var known = Entries.FirstOrDefault(e => string.Equals(e.Path, path, StringComparison.OrdinalIgnoreCase) && !AppRules.ArgumentsMatter(e.Arguments));
            if (known != null) return known;
            string name = null;
            try { name = FileVersionInfo.GetVersionInfo(path).FileDescription?.Trim(); }
            catch (Exception e) when (e is IOException || e is ArgumentException || e is UnauthorizedAccessException) { }
            var entry = new AppEntry { Name = string.IsNullOrEmpty(name) ? AppEntry.FileStem(path) : name, Path = path, IsManual = true };
            Entries = AppList.Sorted(Entries.Concat(new[] { entry }));
            Save();
            Changed?.Invoke();
            return entry;
        }

        public void Remove(AppEntry entry)
        {
            Entries = Entries.Where(e => e != entry).ToList();
            SyncRegistrations();
            Save();
            Changed?.Invoke();
        }

        private List<object> ToSave() => Entries.Where(e => e.Combo != null || e.IsManual).Select(e => e.ToJson()).ToList();

        private void Save()
        {
            var now = Json.Write(ToSave());
            if (now != saved && SettingsFile.Save(FileName, ToSave())) saved = now;
        }

        // MARK: 向系统登记

        public HotKeyCenter.Registration RegistrationOf(string id) => registrations.TryGetValue(id, out var r) ? r : null;

        private void Register(AppEntry entry)
        {
            var id = entry.Id;
            var r = HotKeyCenter.Shared.Update(RegistrationOf(id), entry.Combo, () =>
            {
                var current = Entries.FirstOrDefault(e => e.Id == id);
                if (current != null) Toggle(current);
            });
            if (r == null) registrations.Remove(id);
            else registrations[id] = r;
        }

        /// 让登记情况和列表一致。软件更新后编号变了的，在这里换到新编号名下。
        private void SyncRegistrations()
        {
            foreach (var id in registrations.Keys.Where(id => !Entries.Any(e => e.Id == id && e.Combo != null)).ToList())
            {
                HotKeyCenter.Shared.Unregister(registrations[id]);
                registrations.Remove(id);
            }
            foreach (var e in Entries.Where(e => e.Combo != null && !registrations.ContainsKey(e.Id))) Register(e);
        }

        // MARK: 按下快捷键后做的事

        private void Toggle(AppEntry entry)
        {
            hidden.TryGetValue(entry.Id, out var last);
            var windows = AppWindows.Of(entry);
            var plan = AppRules.Decide(windows, AppWindows.Front(windows), last ?? new List<IntPtr>());
            hidden.Remove(entry.Id);
            switch (plan.Step)
            {
                case AppStep.Launch:
                    Launch(entry);
                    break;
                case AppStep.Activate:
                    AppWindows.Show(plan.Windows);
                    break;
                case AppStep.Minimize:
                    if (AppWindows.Minimize(plan.Windows)) hidden[entry.Id] = plan.Windows;
                    else Toast.Show($"“{entry.Name}”是以管理员身份运行的，系统不允许 Penknife 收起它。", 3);
                    break;
            }
        }

        private void Launch(AppEntry entry)
        {
            // 允许接下来启动的程序自己跳到最前面，否则它可能只在任务栏上闪。
            AllowSetForegroundWindow(-1);
            // 启动时系统可能弹出管理员确认，或去读网络位置，会等很久，不能占着界面线程。
            ShellApps.RunInBackground("启动应用", () =>
            {
                var problem = Start(entry);
                if (problem == null) return;
                Log.Info($"打开 {entry.Name} 失败：{problem}");
                dispatcher.BeginInvoke(new Action(() => Toast.Show($"没能打开“{entry.Name}”：{problem}", 3.5)));
            });
        }

        /// 成功返回 null，失败返回原因。
        private static string Start(AppEntry entry)
        {
            var info = new ProcessStartInfo { UseShellExecute = true };
            if (entry.AppId.Length > 0 && ShellApps.Exists(entry.AppId)) info.FileName = ShellApps.LaunchPath(entry.AppId);
            else if (File.Exists(entry.Path))
            {
                info.FileName = entry.Path;
                info.Arguments = entry.Arguments;
                info.WorkingDirectory = Path.GetDirectoryName(entry.Path);
            }
            else return "找不到这个应用，可能已经卸载或挪了位置。";
            try
            {
                Process.Start(info)?.Dispose();
                return null;
            }
            // 1223：用户在管理员确认框里点了"否"，不算出错。
            catch (Win32Exception e) { return e.NativeErrorCode == 1223 ? null : e.Message; }
            catch (IOException e) { return e.Message; }
        }

        [DllImport("user32")] private static extern bool AllowSetForegroundWindow(int processId);
    }
}
