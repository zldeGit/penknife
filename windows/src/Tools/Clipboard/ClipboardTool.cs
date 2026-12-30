using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;

namespace Toolbox
{
    /// "剪贴板历史"：监视剪贴板、保存历史、呼出列表、把选中的条目粘贴出去。
    public sealed class ClipboardTool : ITool
    {
        private const string FileName = "clipboard.json";

        public string Id => "clipboard";
        public string Title => "剪贴板历史";
        public string IconGlyph => Glyphs.Clipboard;

        public readonly ClipboardStore Store = new ClipboardStore();
        /// 暂停记录。暂停时不看剪贴板，已有的历史照常能用。
        public bool IsPaused { get; private set; }
        private event Action SettingsChanged;

        private readonly Dispatcher dispatcher = Dispatcher.CurrentDispatcher;
        private ShortcutBindings combo;
        private HotKeyCenter.Registration registration;
        private ClipboardWatcher watcher;
        private ClipboardPanel panel;
        // 读到的内容一件一件按顺序处理，先复制的图片不会因为大就排到后复制的文字前面。只在监视线程上改。
        private Task work = Task.CompletedTask;

        public ClipboardTool()
        {
            var d = SettingsFile.Load(FileName).Dict();
            combo = ShortcutBindings.FromJson(d.Get("combo"));
            IsPaused = d.Bool("isPaused");
            Register();
            // 保存 AI 密钥时，把历史里和它相同的条目删掉。
            AISettings.Shared.SecretSaved += Store.Forget;
            Shell.Message += OnSystemMessage;
            if (!IsPaused) StartWatching();
        }

        public void Dispose()
        {
            AISettings.Shared.SecretSaved -= Store.Forget;
            Shell.Message -= OnSystemMessage;
            HotKeyCenter.Shared.Unregister(registration);
            StopWatching();
            panel?.Finish();
            panel = null;
            Store.Dispose();
        }

        /// 历史是攒一小会儿再存盘的，关机、注销前把还没存的补上。
        private void OnSystemMessage(int message, IntPtr w, IntPtr l)
        {
            if (message == Native.WM_QUERYENDSESSION || message == Native.WM_ENDSESSION) Store.SaveNow();
        }

        // MARK: 记录

        /// 从现在开始算，暂停期间或启动之前复制的东西不补记。
        private void StartWatching()
        {
            try { watcher = new ClipboardWatcher(OnCapture); }
            catch (System.ComponentModel.Win32Exception e) { Log.Info("监视剪贴板失败：" + e.Message); }
        }

        private void StopWatching()
        {
            watcher?.Dispose();
            watcher = null;
        }

        private void OnCapture(ClipboardCapture capture)
        {
            work = work.ContinueWith(_ =>
            {
                var image = capture.Text == null ? ClipboardWatcher.SaveImage(capture) : null;
                if (capture.Text == null && image == null) return;
                dispatcher.BeginInvoke(new Action(() =>
                {
                    if (watcher == null) return;
                    if (image != null) Store.AddImage(image); else Store.AddText(capture.Text);
                }));
            }, TaskScheduler.Default);
        }

        public void SetPaused(bool paused)
        {
            if (paused == IsPaused) return;
            IsPaused = paused;
            Save();
            if (paused) StopWatching(); else StartWatching();
            SettingsChanged?.Invoke();
        }

        // MARK: 呼出列表

        private void Register() => registration = HotKeyCenter.Shared.Update(registration, combo, Toggle);

        private void Save() => SettingsFile.Save(FileName, new Dictionary<string, object> { ["combo"] = combo?.ToJson(), ["isPaused"] = IsPaused });

        private void Toggle()
        {
            if (panel == null) panel = new ClipboardPanel(Store);
            panel.Toggle();
        }

        public IEnumerable<object> TrayItems()
        {
            // 等菜单自己收起来再打开，免得菜单收起时把列表的焦点带走。
            yield return Ui.Item("剪贴板历史", () => dispatcher.BeginInvoke(new Action(Toggle), DispatcherPriority.ApplicationIdle));
        }

        // MARK: 设置页

        public FrameworkElement CreatePage() => new LivePage(BuildPage, a => SettingsChanged += a, a => SettingsChanged -= a);

        private UIElement BuildPage()
        {
            var count = Ui.Text("", 13, "Dim");
            var clear = Ui.Button("清空历史…", () => { }, icon: Glyphs.Delete);
            clear.Click += (s, e) => ClearMenu().Popup(clear);
            // 只更新这两处，不重建整页：否则正在录快捷键时复制点东西，录制就断了。
            void Update()
            {
                int images = Store.Items.Count(i => i.IsImage);
                count.Text = $"文字 {Store.Items.Count - images} 条（最多 {ClipboardStore.MaxTextItems}），图片 {images} 张（最多 {ClipboardStore.MaxImageItems}）";
                clear.IsEnabled = Store.Items.Count > 0;
            }
            Update();
            count.Loaded += (s, e) => { Store.Changed += Update; Update(); };
            count.Unloaded += (s, e) => Store.Changed -= Update;

            return Ui.Page(Title, "记下你复制过的文字和图片。按快捷键呼出列表，选一条粘贴出去。", null,
                Ui.Section(null, null,
                    Ui.Line("呼出快捷键", null, new ShortcutEditor("呼出剪贴板历史", combo, () => registration, next => { combo = next; Save(); Register(); })),
                    Ui.Line("暂停记录", "暂停期间复制的内容不会记下来，已有的历史照常能用。", Ui.Switch(IsPaused, SetPaused, "暂停记录"))),
                Ui.Section("历史", null,
                    Ui.Line("已记录", null, count),
                    Ui.Line("打开列表", null, Ui.Row(8, Ui.Button("现在打开列表", Toggle, icon: Glyphs.Clipboard), clear))),
                Ui.Tips("怎么用",
                    "照常复制。Penknife 会把复制过的文字和图片记下来，重启后还在。",
                    "按呼出快捷键打开列表。打字可以搜索，↑↓ 选择，回车粘贴到你正在用的应用里。",
                    "常用的内容可以置顶：置顶的排在最前面，清理旧记录时不会被删。",
                    "复制了时间戳、挤在一行的 JSON、Base64、网址编码、JWT 这类内容时，那一条旁边会多出转换按钮，点一下得到转换结果。",
                    "右键一条文字，可以让 AI 翻译、总结它。",
                    "不记录的内容：在资源管理器里复制的文件；密码管理器声明不要记录的内容；超过 20 万字的文字。"));
        }

        private ContextMenu ClearMenu() => Ui.Menu(new object[]
        {
            Ui.Item("清掉的记录不能恢复，剪贴板里当前的内容不受影响", null, enabled: false),
            new Separator(),
            Ui.Item("清空，但保留置顶的", () => Store.Clear(keepPinned: true)),
            Ui.Item("全部清空", () => Store.Clear(keepPinned: false)),
            new Separator(),
            Ui.Item("取消", null),
        });
    }
}
