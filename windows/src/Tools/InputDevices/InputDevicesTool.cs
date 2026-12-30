using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Threading;

namespace Toolbox
{
    /// "键盘与鼠标"：点击反馈、滚轮反向、显示按键。
    public sealed class InputDevicesTool : ITool
    {
        private const string FileName = "input-devices.json";

        public sealed class Settings
        {
            public bool ShowsClickFeedback = true, ReversesScroll, ReversesHorizontal = true, ReversesSoftwareScroll, ShowsAllKeys;
            public ShortcutBindings KeystrokeKeys;

            public static Settings FromJson(object o)
            {
                var d = o.Dict();
                return new Settings
                {
                    ShowsClickFeedback = d.Bool("clickFeedback", true),
                    ReversesScroll = d.Bool("reverseScroll"),
                    ReversesHorizontal = d.Bool("reverseHorizontal", true),
                    ReversesSoftwareScroll = d.Bool("reverseSoftwareScroll"),
                    ShowsAllKeys = d.Bool("showAllKeys"),
                    KeystrokeKeys = ShortcutBindings.FromJson(d.Get("keystrokeShortcuts")),
                };
            }

            public object ToJson() => new Dictionary<string, object>
            {
                ["clickFeedback"] = ShowsClickFeedback,
                ["reverseScroll"] = ReversesScroll,
                ["reverseHorizontal"] = ReversesHorizontal,
                ["reverseSoftwareScroll"] = ReversesSoftwareScroll,
                ["showAllKeys"] = ShowsAllKeys,
                ["keystrokeShortcuts"] = KeystrokeKeys?.ToJson(),
            };
        }

        /// 测试时打开：照常监听，但不显示光圈和按键，也不改动用户的滚轮。
        public static bool Passive;

        private readonly Settings settings = Settings.FromJson(SettingsFile.Load(FileName));
        private readonly KeyTracker keys = new KeyTracker();
        private readonly KeystrokeDisplay display = new KeystrokeDisplay();
        private HotKeyCenter.Registration registration;
        private bool clickFailed, scrollFailed;
        private event Action Changed;

        public InputListener Listener { get; }
        public ScrollReverser Scroll { get; } = new ScrollReverser();
        /// 显示按键开着没有。故意不存盘：每次启动都是关的，免得忘了关，打字内容一直显示在屏幕上。
        public bool IsShowingKeystrokes { get; private set; }

        public string Id => "inputDevices";
        public string Title => "键盘与鼠标";
        public string IconGlyph => Glyphs.Mouse;

        public InputDevicesTool()
        {
            var dispatcher = Dispatcher.CurrentDispatcher;
            Listener = new InputListener(keys, text => dispatcher.BeginInvoke(DispatcherPriority.Input, new Action(() =>
            {
                // 排队期间可能刚好关掉了。
                if (IsShowingKeystrokes) display.Show(text);
            })));
            Shell.CaptureActiveChanged += Listener.SetSuspended;
            Shell.Message += OnSystemMessage;
            RegisterHotKey();
            Apply();
        }

        /// 改完马上生效并存盘。
        public void Change(Action<Settings> edit)
        {
            var oldKeys = settings.KeystrokeKeys;
            edit(settings);
            Apply();
            if (settings.KeystrokeKeys != oldKeys) RegisterHotKey();
            SettingsFile.Save(FileName, settings.ToJson());
            Changed?.Invoke();
        }

        private void Apply()
        {
            keys.ShowsAllKeys = settings.ShowsAllKeys;
            Scroll.Update(new ScrollReverser.Options { Horizontal = settings.ReversesHorizontal, FromSoftware = settings.ReversesSoftwareScroll });
            if (!settings.ReversesScroll) Scroll.Stop();
            scrollFailed = settings.ReversesScroll && !Scroll.Start();
            Listen();
        }

        private void Listen()
        {
            var wanted = (settings.ShowsClickFeedback ? InputKinds.Mouse : 0) | (IsShowingKeystrokes ? InputKinds.Keyboard : 0);
            var active = Listener.Update(wanted);
            clickFailed = (wanted & ~active & InputKinds.Mouse) != 0;
            IsShowingKeystrokes = (active & InputKinds.Keyboard) != 0;
        }

        public void ToggleKeystrokes()
        {
            bool turnOn = !IsShowingKeystrokes;
            IsShowingKeystrokes = turnOn;
            Listen();
            if (!turnOn) display.Hide();
            Toast.Show(!turnOn ? "已停止显示按键" : IsShowingKeystrokes ? "开始显示按键" : "没能开始显示按键，请重新打开 Penknife 再试。");
            Changed?.Invoke();
        }

        private void RegisterHotKey() =>
            registration = HotKeyCenter.Shared.Update(registration, settings.KeystrokeKeys, ToggleKeystrokes);

        private void OnSystemMessage(int message, IntPtr w, IntPtr l)
        {
            // 系统觉得监听反应慢时会悄悄停掉它，也不通知；睡眠唤醒时最容易发生，这时重装一次。18：从睡眠恢复。
            if (message != Native.WM_POWERBROADCAST || (int)w != 18 || !Scroll.IsRunning) return;
            Scroll.Stop();
            scrollFailed = !Scroll.Start();
        }

        // MARK: 界面

        public IEnumerable<object> TrayItems()
        {
            yield return Ui.Item("显示按键（开/关）", ToggleKeystrokes, IsShowingKeystrokes);
        }

        public FrameworkElement CreatePage() => new LivePage(BuildPage, a => Changed += a, a => Changed -= a, () =>
        {
            // 之前没装上的，打开设置页时再试一次。
            if (clickFailed || scrollFailed) Apply();
        });

        private UIElement BuildPage() => Ui.Page(Title, "点击反馈、滚轮反向和显示按键。", null,
            Ui.Section("鼠标点击", null,
                Switch("点击反馈 · 轻轻收紧", "按下时光圈轻轻收紧，按住时保持显示，松开后淡出。", settings.ShowsClickFeedback, (s, on) => s.ShowsClickFeedback = on),
                clickFailed ? Ui.Status("没能监听鼠标点击，请重新打开 Penknife 再试。", "Warn") : null),
            Ui.Section("鼠标滚轮", null,
                Switch("滚轮反向（触摸板不变）", null, settings.ReversesScroll, (s, on) => s.ReversesScroll = on),
                scrollFailed ? Ui.Status("没能开启滚轮反向，请重新打开 Penknife 再试。", "Warn") : null,
                settings.ReversesScroll ? Switch("横向滚动也反向", null, settings.ReversesHorizontal, (s, on) => s.ReversesHorizontal = on) : null,
                settings.ReversesScroll ? Switch("远程控制软件发来的滚动也反向（例如 UU 远程）", null, settings.ReversesSoftwareScroll, (s, on) => s.ReversesSoftwareScroll = on) : null),
            Ui.Section("显示按键", null,
                Ui.Line("把按下的键显示在屏幕下方", null, Ui.Switch(IsShowingKeystrokes, on => ToggleKeystrokes(), "把按下的键显示在屏幕下方")),
                Switch("普通打字也显示", "关着时只显示组合键和回车、方向键等。打开后打的每个字都会显示，输密码前请先关掉。", settings.ShowsAllKeys, (s, on) => s.ShowsAllKeys = on),
                Ui.Line("开关快捷键", null, new ShortcutEditor("显示按键", settings.KeystrokeKeys, () => registration, v => Change(s => s.KeystrokeKeys = v)))));

        private UIElement Switch(string title, string detail, bool value, Action<Settings, bool> set) =>
            Ui.Line(title, detail, Ui.Switch(value, on => Change(s => set(s, on)), title));

        public void Dispose()
        {
            Shell.CaptureActiveChanged -= Listener.SetSuspended;
            Shell.Message -= OnSystemMessage;
            HotKeyCenter.Shared.Unregister(registration);
            IsShowingKeystrokes = false;
            Listener.Dispose();
            Scroll.Stop();
            display.Hide();
        }
    }
}
