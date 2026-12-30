using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media.Imaging;

namespace Toolbox
{
    /// 主窗口：左边是工具列表，右边是选中工具的设置页。关掉就整个丢弃，下次打开再建。
    public sealed class MainWindow : Window
    {
        private const string FileName = "app.json";
        private readonly IReadOnlyList<ITool> tools;
        private readonly ContentControl page = new ContentControl { Focusable = false };
        private readonly Dictionary<string, RadioButton> buttons = new Dictionary<string, RadioButton>();
        /// 上次停在哪一页，只在这次运行期间记住。
        private static string lastTool;

        public MainWindow(IReadOnlyList<ITool> tools)
        {
            Theme.Load();
            this.tools = tools;
            Title = "Penknife";
            FontFamily = Theme.Font;
            FontSize = 13;
            UseLayoutRounding = true;
            MinWidth = 760;
            MinHeight = 480;
            SetResourceReference(BackgroundProperty, "Window");
            SetResourceReference(ForegroundProperty, "Text");
            using (var s = typeof(MainWindow).Assembly.GetManifestResourceStream("Penknife.ico"))
                if (s != null) Icon = BitmapFrame.Create(s, BitmapCreateOptions.None, BitmapCacheOption.OnLoad);

            var saved = SettingsFile.Load(FileName).Dict();
            // 上次可能是在更大的显示器上拉的。放不下时标题栏会跑到屏幕外面，拖不动也关不掉。
            var display = Displays.AtCursor();
            double roomX = display.Work.Width / display.Scale, roomY = display.Work.Height / display.Scale;
            MinWidth = Math.Min(MinWidth, roomX);
            MinHeight = Math.Min(MinHeight, roomY);
            Width = Math.Max(MinWidth, Math.Min(saved.Num("width", 900), roomX));
            Height = Math.Max(MinHeight, Math.Min(saved.Num("height", 640), roomY));
            WindowStartupLocation = WindowStartupLocation.CenterScreen;

            Content = CreateContent();
            Select(lastTool ?? tools.FirstOrDefault()?.Id);
        }

        private UIElement CreateContent()
        {
            var list = new StackPanel { Margin = new Thickness(8, 10, 8, 8) };
            foreach (var tool in tools)
            {
                var b = new RadioButton { Content = tool.Title, Tag = tool.IconGlyph, GroupName = "tools" };
                b.SetResourceReference(StyleProperty, "Nav");
                System.Windows.Automation.AutomationProperties.SetName(b, tool.Title);
                b.Checked += (s, e) => Show(tool);
                buttons[tool.Id] = b;
                list.Children.Add(b);
            }
            var auto = Ui.Switch(AutoStart.Enabled, on => AutoStart.Enabled = on, "开机时启动");
            auto.Content = "开机时启动";
            auto.Margin = new Thickness(18, 0, 0, 16);

            var side = new DockPanel { Width = 206 };
            DockPanel.SetDock(auto, Dock.Bottom);
            side.Children.Add(auto);
            side.Children.Add(list);
            var root = new DockPanel();
            DockPanel.SetDock(side, Dock.Left);
            root.Children.Add(side);
            var line = new Border { Width = 1 };
            line.SetResourceReference(Border.BackgroundProperty, "Line");
            DockPanel.SetDock(line, Dock.Left);
            root.Children.Add(line);
            root.Children.Add(page);
            return root;
        }

        public void Select(string id)
        {
            if (id != null && buttons.TryGetValue(id, out var b)) b.IsChecked = true;
        }

        private void Show(ITool tool)
        {
            lastTool = tool.Id;
            ShortcutRecorder.Shared.Stop();
            try { page.Content = tool.CreatePage(); }
            catch (Exception e)
            {
                Log.Info($"打开 {tool.Title} 的设置页出错：{e}");
                page.Content = Ui.Page(tool.Title, "这一页打不开。", null, Ui.Section(null, null, Ui.Status(e.Message, "Bad")));
            }
        }

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            Theme.Decorate(this);
        }

        /// 窗口不在最前面了就结束录制，免得快捷键一直处于暂停状态。
        protected override void OnDeactivated(EventArgs e)
        {
            base.OnDeactivated(e);
            ShortcutRecorder.Shared.Stop();
        }

        protected override void OnClosing(CancelEventArgs e)
        {
            base.OnClosing(e);
            if (e.Cancel) return;
            var size = RestoreBounds;
            if (!size.IsEmpty) SettingsFile.Save(FileName, new Dictionary<string, object> { ["width"] = size.Width, ["height"] = size.Height });
        }

        protected override void OnClosed(EventArgs e)
        {
            base.OnClosed(e);
            // 让设置页走一遍离开的流程（存盘、摘掉事件）。
            page.Content = null;
            Content = null;
        }
    }
}
