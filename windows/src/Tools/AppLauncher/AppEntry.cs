using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;

namespace Toolbox
{
    /// 列表里的一个应用，以及给它设的快捷键（没设时为 null）。
    public sealed class AppEntry
    {
        public string Name = "";
        /// 系统给应用的编号（AppUserModelID）。手动添加的程序没有，为空。
        public string AppId = "";
        /// 程序文件的路径。商店应用没有，为空；文件资源管理器这类是"::{…}"。
        public string Path = "";
        /// 快捷方式里写的启动参数。
        public string Arguments = "";
        /// 用户自己用"添加程序…"加进来的。
        public bool IsManual;
        public ShortcutBindings Combo;

        public string Id => AppId.Length > 0 ? AppId : Path;

        /// 真正的程序文件名（不带 .exe）。没有程序文件的返回空。
        public string ProgramName => Path.StartsWith("::") ? "" : FileStem(StartedProgram ?? Path);

        /// 有些软件的快捷方式指向更新程序，由它再去启动真正的程序，例如 Update.exe --processStart Discord.exe。
        public string StartedProgram
        {
            get
            {
                var m = Regex.Match(Arguments, "--processStart[= ]+(?:\"([^\"]+)\"|(\\S+))", RegexOptions.IgnoreCase);
                return m.Success ? m.Groups[1].Value + m.Groups[2].Value : null;
            }
        }

        // 这里的路径可能是网址或带特殊字符，系统的 Path 类遇到会抛异常，所以自己切。
        public static string FileName(string path) => path.Substring(path.LastIndexOfAny(new[] { '\\', '/' }) + 1);

        public static string FileStem(string path)
        {
            var name = FileName(path);
            int dot = name.LastIndexOf('.');
            return dot > 0 ? name.Substring(0, dot) : name;
        }

        public static string Extension(string path)
        {
            var name = FileName(path);
            int dot = name.LastIndexOf('.');
            return dot > 0 ? name.Substring(dot).ToLowerInvariant() : "";
        }

        // MARK: 存取

        public object ToJson()
        {
            var d = new Dictionary<string, object> { ["name"] = Name };
            if (AppId.Length > 0) d["appId"] = AppId;
            if (Path.Length > 0) d["path"] = Path;
            if (Arguments.Length > 0) d["arguments"] = Arguments;
            if (IsManual) d["manual"] = true;
            if (Combo != null) d["combo"] = Combo.ToJson();
            return d;
        }

        public static AppEntry FromJson(object o)
        {
            var d = o.Dict();
            var e = new AppEntry
            {
                Name = d.Str("name", ""), AppId = d.Str("appId", ""), Path = d.Str("path", ""), Arguments = d.Str("arguments", ""),
                IsManual = d.Bool("manual"), Combo = ShortcutBindings.FromJson(d.Get("combo")),
            };
            if (e.Name.Length == 0) e.Name = e.ProgramName;
            return e.Id.Length == 0 ? null : e;
        }
    }

    /// 应用列表的整理规则：过滤、合并、排序、搜索。和界面、系统都无关，方便单独测试。
    public static class AppList
    {
        private static readonly HashSet<string> documents = new HashSet<string>
            { ".url", ".chm", ".hlp", ".pdf", ".rtf", ".txt", ".md", ".htm", ".html", ".doc", ".docx", ".xps", ".ini", ".log" };

        /// 开始菜单里混着网址、说明文档、卸载程序。拿不准的都留下，宁可多列。
        public static bool IsApp(AppEntry e)
        {
            var target = e.Path.Length > 0 ? e.Path : e.AppId;
            if (Regex.IsMatch(target, "^(https?|mailto):", RegexOptions.IgnoreCase)) return false;
            if (documents.Contains(AppEntry.Extension(e.Path))) return false;
            var file = AppEntry.FileStem(e.Path).ToLowerInvariant();
            if (file == "msiexec" && Regex.IsMatch(e.Arguments, "[/-](x|uninstall)", RegexOptions.IgnoreCase)) return false;
            // 只认几种固定的文件名，像 UninstallTool 这种本身就是应用的不受影响。
            return !Regex.IsMatch(file, @"^(uninst|uninstall|uninstaller|unins\d*|uninstall .*)$") && !e.Name.StartsWith("卸载");
        }

        /// 同一个程序可能在开始菜单里有两个一模一样的入口，只留一个。留编号更像样的，不留拿路径当编号的。
        public static List<AppEntry> Tidy(IEnumerable<AppEntry> scanned) => scanned.Where(IsApp)
            .GroupBy(e => e.Path.Length == 0 ? e.AppId : e.Name + "\n" + e.Path + "\n" + e.Arguments, StringComparer.OrdinalIgnoreCase)
            .Select(g => g.OrderBy(e => e.AppId.Contains("\\")).ThenBy(e => e.AppId, StringComparer.Ordinal).First()).ToList();

        /// 把扫描到的和原有的（设了快捷键的、手动添加的）合在一起，按名称排序。
        public static List<AppEntry> Merge(IEnumerable<AppEntry> scanned, IEnumerable<AppEntry> existing)
        {
            var merged = scanned.ToList();
            foreach (var old in existing.Where(e => e.Combo != null || e.IsManual))
            {
                // 有的软件一更新编号就变（编号里带版本号），编号对不上时再按程序和参数找。
                var match = merged.FirstOrDefault(e => Same(e.Id, old.Id))
                    ?? (old.Path.Length == 0 ? null : merged.FirstOrDefault(e => e.Combo == null && Same(e.Path, old.Path) && Same(e.Arguments, old.Arguments)));
                if (match == null) merged.Add(old);
                else if (match.Combo == null) match.Combo = old.Combo;
            }
            return Sorted(merged);
        }

        public static List<AppEntry> Sorted(IEnumerable<AppEntry> entries) =>
            entries.OrderBy(e => e.Name, Comparer<string>.Create(StrCmpLogicalW)).ThenBy(e => e.Id, StringComparer.Ordinal).ToList();

        /// 按关键字搜索。显示名称和程序文件名都能搜到，例如"微信"和"Weixin"。
        /// 和关键字完全一样的排最前，其次是以关键字开头的，其余保持原来的顺序。
        public static List<AppEntry> Matching(IEnumerable<AppEntry> entries, string keyword)
        {
            keyword = (keyword ?? "").Trim();
            if (keyword.Length == 0) return entries.ToList();
            int Rank(AppEntry e) => new[] { e.Name, e.ProgramName }.Min(n =>
                Same(n, keyword) ? 0 : n.StartsWith(keyword, StringComparison.OrdinalIgnoreCase) ? 1 : n.IndexOf(keyword, StringComparison.OrdinalIgnoreCase) >= 0 ? 2 : 3);
            return entries.Select(e => new { e, rank = Rank(e) }).Where(x => x.rank < 3).OrderBy(x => x.rank).Select(x => x.e).ToList();
        }

        private static bool Same(string a, string b) => string.Equals(a, b, StringComparison.OrdinalIgnoreCase);

        // 和资源管理器里按名称排序的规则一样：数字按大小排，中文按拼音排。
        [DllImport("shlwapi", CharSet = CharSet.Unicode)] private static extern int StrCmpLogicalW(string a, string b);
    }
}
