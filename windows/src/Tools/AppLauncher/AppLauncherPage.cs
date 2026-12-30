using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Toolbox
{
    /// "快捷键打开应用"的设置页。标题和搜索框只建一次，变的只有下面的列表，所以打字时焦点不会丢。
    public sealed class AppLauncherPage : ContentControl
    {
        private readonly AppLauncherTool tool;
        private readonly TextBox search;
        private readonly RowList list;
        private IconLoader icons;

        public AppLauncherPage(AppLauncherTool tool)
        {
            this.tool = tool;
            Focusable = false;
            search = Ui.Input("", "搜索应用", text =>
            {
                Fill();
                list.ScrollToTop();
            });
            search.Width = 180;
            System.Windows.Automation.AutomationProperties.SetName(search, "搜索应用");
            list = new RowList(Build);
            Content = Ui.Frame(tool.Title, "在任何地方按下快捷键：应用没开就启动，开着就切到最前面；已经在最前面时再按一次就收起。",
                Ui.Row(8, search, Ui.Button("添加程序…", AddProgram, icon: Glyphs.Add, tip: "列表里是开始菜单中的全部应用。没有的（例如免安装的软件），在这里选它的 .exe 文件。")), list);

            Loaded += (s, e) =>
            {
                icons = icons ?? new IconLoader();
                Fill();
                tool.Changed -= Fill;
                tool.Changed += Fill;
                tool.Refresh();
            };
            Unloaded += (s, e) =>
            {
                tool.Changed -= Fill;
                list.ItemsSource = null;
                icons?.Dispose();
                icons = null;
            };
        }

        private sealed class AppRow { public AppEntry Entry; public string Detail; public bool First, Last; }
        private sealed class Notice { public string Text; }

        private void Fill()
        {
            var found = AppList.Matching(tool.Entries, search.Text);
            var sameName = new HashSet<string>(tool.Entries.GroupBy(e => e.Name).Where(g => g.Count() > 1).Select(g => g.Key));
            var items = new List<object>();

            void Group(string title, List<AppEntry> entries)
            {
                if (entries.Count == 0) return;
                items.Add(title);
                items.AddRange(entries.Select((e, i) => new AppRow { Entry = e, Detail = Detail(e, sameName), First = i == 0, Last = i == entries.Count - 1 }));
            }
            // 还没扫描完时，手动添加的那几个不单独先露面，等列表齐了一起出现。
            Group("已设置快捷键", found.Where(e => e.Combo != null).ToList());
            if (tool.HasScanned) Group("应用", found.Where(e => e.Combo == null).ToList());

            if (!tool.HasScanned) items.Add(new Notice { Text = "正在读取应用列表…" });
            else if (items.Count == 0) items.Add(new Notice { Text = search.Text.Trim().Length == 0 ? "没有找到应用。" : $"没有找到“{search.Text.Trim()}”。" });
            list.ItemsSource = items;
        }

        /// 名称下面的小字：平时没有，只在需要说明时出现。
        private string Detail(AppEntry e, ISet<string> sameName)
        {
            if (tool.Missing.Contains(e.Id)) return e.IsManual ? "找不到这个程序文件：" + e.Path : "找不到这个应用，可能已经卸载。清除快捷键后它会从列表里消失。";
            // 重名的写出位置，才分得清谁是谁。
            return e.IsManual || sameName.Contains(e.Name) ? (e.Path.Length > 0 ? e.Path : e.AppId) : null;
        }

        private UIElement Build(object item)
        {
            if (item is string title)
            {
                var t = Ui.Text(title, 13, bold: true);
                t.Margin = new Thickness(24, 4, 24, 7);
                return t;
            }
            if (item is Notice notice)
            {
                var t = Ui.Text(notice.Text, 13, "Dim");
                t.HorizontalAlignment = HorizontalAlignment.Center;
                t.Margin = new Thickness(24, 60, 24, 24);
                return t;
            }
            return BuildRow((AppRow)item);
        }

        private UIElement BuildRow(AppRow row)
        {
            var entry = row.Entry;
            var image = new Image { Width = 28, Height = 28 };
            RenderOptions.SetBitmapScalingMode(image, BitmapScalingMode.HighQuality);
            var icon = new Border { Child = image };
            icons?.Get(entry, i =>
            {
                if (i != null) image.Source = i;
                else icon.Child = Ui.Glyph(Glyphs.Windows, 20, "Dim");
            });

            UIElement control = new ShortcutEditor(entry.Name, entry.Combo, () => tool.RegistrationOf(entry.Id), combo => tool.SetCombo(entry.Id, combo));
            if (entry.IsManual) control = Ui.Row(4, control, Ui.Button(null, () => tool.Remove(entry), "Flat", Glyphs.Delete, "从列表里移除（不会删除程序）"));

            // 一组的各行拼成一张圆角卡片。每行自己画自己那一段，列表才能只建看得见的行。
            var content = new Grid();
            if (!row.First)
            {
                var line = new Border { Height = 1, Margin = new Thickness(14, 0, 14, 0), VerticalAlignment = VerticalAlignment.Top, Opacity = 0.6 };
                line.SetResourceReference(Border.BackgroundProperty, "Line");
                content.Children.Add(line);
            }
            content.Children.Add(new Border { Padding = new Thickness(14, 8, 14, 8), Child = Ui.Line(entry.Name, row.Detail, control, icon) });
            double top = row.First ? 8 : 0, bottom = row.Last ? 8 : 0;
            var card = new Border
            {
                Child = content, Margin = new Thickness(24, 0, 24, row.Last ? 18 : 0),
                CornerRadius = new CornerRadius(top, top, bottom, bottom), BorderThickness = new Thickness(1, row.First ? 1 : 0, 1, row.Last ? 1 : 0),
            };
            card.SetResourceReference(Border.BackgroundProperty, "Card");
            card.SetResourceReference(Border.BorderBrushProperty, "Line");
            return card;
        }

        private void AddProgram()
        {
            var dialog = new Microsoft.Win32.OpenFileDialog { Title = "选择程序", Filter = "程序 (*.exe)|*.exe" };
            if (dialog.ShowDialog(Window.GetWindow(this)) != true) return;
            // 列表很长，直接搜出它来，用户马上就能设快捷键。
            search.Text = tool.AddProgram(dialog.FileName).Name;
        }

        /// 只建看得见的行的列表。公共样式里的 ListBox 是整块滚动的，会把上百行一次全建出来，所以这里自带模板。
        private sealed class RowList : ItemsControl
        {
            private readonly Func<object, UIElement> build;

            public RowList(Func<object, UIElement> build)
            {
                this.build = build;
                Focusable = false;
                var scroll = new FrameworkElementFactory(typeof(ScrollViewer), "scroll");
                scroll.SetValue(ScrollViewer.CanContentScrollProperty, true);
                scroll.SetValue(ScrollViewer.VerticalScrollBarVisibilityProperty, ScrollBarVisibility.Auto);
                scroll.SetValue(FocusableProperty, false);
                scroll.AppendChild(new FrameworkElementFactory(typeof(ItemsPresenter)));
                Template = new ControlTemplate(typeof(ItemsControl)) { VisualTree = scroll };
                ItemsPanel = new ItemsPanelTemplate(new FrameworkElementFactory(typeof(VirtualizingStackPanel)));
                VirtualizingPanel.SetScrollUnit(this, ScrollUnit.Pixel);
            }

            public void ScrollToTop() => (GetTemplateChild("scroll") as ScrollViewer)?.ScrollToTop();

            protected override void PrepareContainerForItemOverride(DependencyObject element, object item)
            {
                base.PrepareContainerForItemOverride(element, item);
                ((ContentPresenter)element).Content = build(item);
            }

            protected override void ClearContainerForItemOverride(DependencyObject element, object item)
            {
                base.ClearContainerForItemOverride(element, item);
                ((ContentPresenter)element).Content = null;
            }
        }
    }
}
