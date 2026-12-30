using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;

namespace Toolbox
{
    /// 窗口管理：用快捷键把当前窗口摆到左半屏、右半屏、铺满，或者挪到另一块显示器。
    public sealed class WindowManagerTool : ITool
    {
        private const string FileName = "window-manager.json";

        private sealed class Info
        {
            public WindowAction Action;
            /// 设置文件里的名字，和 Mac 版一致。
            public string Name, Title, Detail;
        }

        private static readonly Info[] actions =
        {
            new Info { Action = WindowAction.LeftHalf, Name = "leftHalf", Title = "左半屏", Detail = "窗口占满屏幕左边一半" },
            new Info { Action = WindowAction.RightHalf, Name = "rightHalf", Title = "右半屏", Detail = "窗口占满屏幕右边一半" },
            new Info { Action = WindowAction.TopHalf, Name = "topHalf", Title = "上半屏", Detail = "窗口占满屏幕上边一半" },
            new Info { Action = WindowAction.BottomHalf, Name = "bottomHalf", Title = "下半屏", Detail = "窗口占满屏幕下边一半" },
            new Info { Action = WindowAction.Maximize, Name = "maximize", Title = "最大化", Detail = "窗口铺满屏幕的可用区域，任务栏仍然看得见（不是全屏）" },
            new Info { Action = WindowAction.CompactCenter, Name = "compactCenter", Title = "缩小居中", Detail = "窗口缩成屏幕的六成宽、七成高，放在正中间。和“最大化”相反，用来把铺满的窗口收回来" },
            new Info { Action = WindowAction.Center, Name = "center", Title = "居中", Detail = "窗口挪到屏幕正中间，大小不变" },
            new Info { Action = WindowAction.NextDisplay, Name = "nextDisplay", Title = "移到下一块显示器", Detail = "窗口挪到另一块显示器上，位置和大小按比例保持" },
        };

        private readonly Dictionary<WindowAction, ShortcutBindings> combos = new Dictionary<WindowAction, ShortcutBindings>();
        private readonly Dictionary<WindowAction, HotKeyCenter.Registration> registrations = new Dictionary<WindowAction, HotKeyCenter.Registration>();

        public string Id => "windowManager";
        public string Title => "窗口管理";
        public string IconGlyph => Glyphs.Windows;
        public IEnumerable<object> TrayItems() => new object[0];

        public WindowManagerTool()
        {
            var saved = SettingsFile.Load(FileName).Dict().Get("combos").Dict();
            foreach (var info in actions)
                if (ShortcutBindings.FromJson(saved.Get(info.Name)) is ShortcutBindings b)
                {
                    combos[info.Action] = b;
                    Register(info.Action);
                }
        }

        public void Dispose()
        {
            foreach (var r in registrations.Values) HotKeyCenter.Shared.Unregister(r);
            registrations.Clear();
        }

        private ShortcutBindings Combo(WindowAction a) => combos.TryGetValue(a, out var b) ? b : null;
        private HotKeyCenter.Registration Registration(WindowAction a) => registrations.TryGetValue(a, out var r) ? r : null;

        private void Register(WindowAction action) =>
            registrations[action] = HotKeyCenter.Shared.Update(Registration(action), Combo(action), () => Perform(action));

        private void SetCombo(WindowAction action, ShortcutBindings value)
        {
            combos[action] = value;
            Register(action);
            SettingsFile.Save(FileName, new Dictionary<string, object>
            {
                ["combos"] = actions.Where(i => Combo(i.Action) != null).ToDictionary(i => i.Name, i => Combo(i.Action).ToJson()),
            });
        }

        /// 对当前最前面的窗口执行一个动作。快捷键按下时调用。
        private static async void Perform(WindowAction action)
        {
            // 按下的那一刻就定好是哪个窗口，摆的过程中用户切走了也不会摆错。
            var window = WindowMover.FrontTarget();
            var outcome = WindowMover.Outcome.NoWindow;
            if (window != IntPtr.Zero)
            {
                try { outcome = await Task.Run(() => WindowMover.Perform(window, action, Displays.All())); }
                catch (Exception e)
                {
                    Log.Info("摆放窗口出错：" + e.Message);
                    outcome = WindowMover.Outcome.Refused;
                }
            }
            switch (outcome)
            {
                case WindowMover.Outcome.NoWindow: Toast.Show("没有找到可以摆放的窗口"); break;
                case WindowMover.Outcome.FullScreen: Toast.Show("这个窗口正处于全屏状态，先退出全屏再摆放"); break;
                case WindowMover.Outcome.SingleDisplay: Toast.Show("现在只接了一块显示器"); break;
                case WindowMover.Outcome.Elevated: Toast.Show("这个窗口以管理员身份运行，Penknife 没有权限挪它", 3); break;
                case WindowMover.Outcome.NotResponding: Toast.Show("这个窗口没有响应，等它恢复后再摆放"); break;
                case WindowMover.Outcome.Refused: Toast.Show("这个窗口不允许被移动"); break;
            }
        }

        // MARK: 设置页

        // 快捷键控件自己会刷新，这一页没有别的状态，不需要 LivePage。
        public FrameworkElement CreatePage() => (FrameworkElement)Ui.Page(Title,
            "用快捷键把当前窗口摆到左半屏、右半屏、铺满，或者挪到另一块显示器。", null,
            Ui.Section("动作和快捷键", null, actions.Select(i => Ui.Line(i.Title, i.Detail,
                new ShortcutEditor(i.Title, Combo(i.Action), () => Registration(i.Action), b => SetCombo(i.Action, b)), Icon(i.Action))).ToArray()),
            Ui.Tips("说明",
                "动作作用在当前最前面的那个窗口上，窗口在哪块显示器，就在哪块显示器上摆。",
                "摆放时会避开任务栏。",
                "大小固定的窗口只会被挪动，不会被拉伸。",
                "以管理员身份运行的窗口，系统不让 Penknife 挪动。",
                "默认不预设任何快捷键，免得和你已经装的其他工具抢键。"));

        /// 一个外框代表屏幕，里面一块填充代表窗口。
        private static UIElement Icon(WindowAction action)
        {
            if (action == WindowAction.NextDisplay)
            {
                var two = new Grid { Width = 24, Height = 17 };
                two.Children.Add(Frame(16, 11, null, HorizontalAlignment.Left, VerticalAlignment.Top));
                two.Children.Add(Frame(16, 11, Fill(12, 7), HorizontalAlignment.Right, VerticalAlignment.Bottom));
                return two;
            }
            // 外框里面能填的地方是 20×13。
            var fill = Fill(20, 13);
            switch (action)
            {
                case WindowAction.LeftHalf: fill.Width = 10; fill.HorizontalAlignment = HorizontalAlignment.Left; break;
                case WindowAction.RightHalf: fill.Width = 10; fill.HorizontalAlignment = HorizontalAlignment.Right; break;
                case WindowAction.TopHalf: fill.Height = 6.5; fill.VerticalAlignment = VerticalAlignment.Top; break;
                case WindowAction.BottomHalf: fill.Height = 6.5; fill.VerticalAlignment = VerticalAlignment.Bottom; break;
                case WindowAction.CompactCenter: fill.Width = 14; fill.Height = 8; break;
                case WindowAction.Center: fill.Width = 8; fill.Height = 6; break;
            }
            return Frame(24, 17, fill, HorizontalAlignment.Center, VerticalAlignment.Center);
        }

        private static Border Fill(double width, double height)
        {
            var b = new Border { Width = width, Height = height, CornerRadius = new CornerRadius(1) };
            b.SetResourceReference(Border.BackgroundProperty, "Dim");
            return b;
        }

        private static Border Frame(double width, double height, UIElement child, HorizontalAlignment x, VerticalAlignment y)
        {
            var b = new Border { Width = width, Height = height, BorderThickness = new Thickness(1), Padding = new Thickness(1), CornerRadius = new CornerRadius(3), Child = child, HorizontalAlignment = x, VerticalAlignment = y };
            b.SetResourceReference(Border.BorderBrushProperty, "Dim");
            return b;
        }
    }
}
