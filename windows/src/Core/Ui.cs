using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;

namespace Toolbox
{
    /// 系统自带图标字体里用到的几个图标。
    public static class Glyphs
    {
        public const string Keyboard = "\uE765", Camera = "\uE722", Clipboard = "\uF0E3", Windows = "\uE737", Spark = "\uE945", Mouse = "\uE962",
            Coffee = "\uEC32", Search = "\uE721", Close = "\uE711", Add = "\uE710", Remove = "\uE738", Down = "\uE70D", Delete = "\uE74D", Pin = "\uE718",
            Unpin = "\uE77A", Copy = "\uE8C8", Save = "\uE74E", Undo = "\uE7A7", Picture = "\uE8B9", Warning = "\uE7BA", Good = "\uE73E",
            Arrow = "\uE8AD", Square = "\uE739", Mosaic = "\uE80A", Text = "\uE8D2", Folder = "\uE838", Settings = "\uE713";
    }

    /// 搭界面用的小工具。所有设置页长得一样，靠的是都从这里取部件。
    public static class Ui
    {
        public static T Colored<T>(this T e, string brush) where T : FrameworkElement
        {
            e.SetResourceReference(e is Control ? Control.ForegroundProperty : TextBlock.ForegroundProperty, brush);
            return e;
        }

        public static T At<T>(this T e, int column = 0, int row = 0) where T : UIElement
        {
            Grid.SetColumn(e, column);
            Grid.SetRow(e, row);
            return e;
        }

        public static TextBlock Text(string text, double size = 13, string color = "Text", bool bold = false) =>
            new TextBlock { Text = text, FontSize = size, TextWrapping = TextWrapping.Wrap, FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal, VerticalAlignment = VerticalAlignment.Center }.Colored(color);

        public static TextBlock Glyph(string icon, double size = 14, string color = null)
        {
            var t = new TextBlock { Text = icon, FontSize = size, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
            t.SetResourceReference(TextBlock.FontFamilyProperty, "IconFont");
            // 不指定颜色时跟着所在的按钮走，按钮变成强调色时图标也跟着变。
            if (color != null) t.Colored(color);
            else t.SetBinding(TextBlock.ForegroundProperty, new System.Windows.Data.Binding("Foreground") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.FindAncestor, typeof(Control), 1) });
            return t;
        }

        public static StackPanel Row(double gap, params UIElement[] items) => Stack(Orientation.Horizontal, gap, items);
        public static StackPanel Column(double gap, params UIElement[] items) => Stack(Orientation.Vertical, gap, items);

        private static StackPanel Stack(Orientation o, double gap, UIElement[] items)
        {
            var p = new StackPanel { Orientation = o };
            foreach (var item in items.Where(i => i != null))
            {
                if (p.Children.Count > 0 && item is FrameworkElement f)
                {
                    var m = f.Margin;
                    if (o == Orientation.Horizontal) m.Left += gap; else m.Top += gap;
                    f.Margin = m;
                }
                p.Children.Add(item);
            }
            return p;
        }

        public static Button Button(string text, Action onClick, string style = null, string icon = null, string tip = null)
        {
            var b = new Button { ToolTip = tip };
            b.SetResourceReference(FrameworkElement.StyleProperty, style ?? (object)typeof(Button));
            object label = text;
            if (icon != null) label = text == null ? (object)Glyph(icon) : Row(6, Glyph(icon), ButtonText(text));
            else if (text != null) label = ButtonText(text);
            b.Content = label;
            if (tip != null || text != null) System.Windows.Automation.AutomationProperties.SetName(b, text ?? tip);
            b.Click += (s, e) => onClick();
            return b;
        }

        /// 按钮、菜单项里的文字：颜色跟着按钮走，按钮变成强调色时文字也跟着变。
        public static TextBlock ButtonText(string text)
        {
            var t = new TextBlock { Text = text, VerticalAlignment = VerticalAlignment.Center };
            t.SetBinding(TextBlock.ForegroundProperty, new System.Windows.Data.Binding("Foreground") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.FindAncestor, typeof(Control), 1) });
            return t;
        }

        public static CheckBox Switch(bool value, Action<bool> onChange, string name = null)
        {
            var c = new CheckBox { IsChecked = value, VerticalAlignment = VerticalAlignment.Center };
            if (name != null) System.Windows.Automation.AutomationProperties.SetName(c, name);
            c.Click += (s, e) => onChange(c.IsChecked == true);
            return c;
        }

        public static ComboBox Choice<T>(IEnumerable<KeyValuePair<T, string>> options, T selected, Action<T> onChange)
        {
            var box = new ComboBox { VerticalAlignment = VerticalAlignment.Center };
            foreach (var o in options)
            {
                var item = new ComboBoxItem { Content = o.Value, Tag = o.Key };
                box.Items.Add(item);
                if (EqualityComparer<T>.Default.Equals(o.Key, selected)) box.SelectedItem = item;
            }
            box.SelectionChanged += (s, e) => { if (box.SelectedItem is ComboBoxItem i) onChange((T)i.Tag); };
            return box;
        }

        public static TextBox Input(string value, string hint, Action<string> onChange)
        {
            var t = new TextBox { Text = value ?? "", Tag = hint, VerticalAlignment = VerticalAlignment.Center };
            t.TextChanged += (s, e) => onChange(t.Text);
            return t;
        }

        /// 可以选中复制的文字。
        public static TextBox Selectable(string text, string color = "Text")
        {
            var t = new TextBox { Text = text }.Colored(color);
            t.SetResourceReference(FrameworkElement.StyleProperty, "ReadOnlyText");
            return t;
        }

        // MARK: 设置页

        /// 一页设置：上面是标题和一句说明，下面是若干块卡片。
        public static UIElement Page(string title, string subtitle, UIElement headerRight, params UIElement[] sections)
        {
            var body = Column(18, sections);
            body.Margin = new Thickness(24, 4, 24, 24);
            return Frame(title, subtitle, headerRight, new ScrollViewer { Content = body, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Focusable = false });
        }

        public static UIElement Frame(string title, string subtitle, UIElement headerRight, UIElement body)
        {
            var root = new DockPanel();
            var header = new Grid { Margin = new Thickness(24, 20, 24, 14) };
            header.ColumnDefinitions.Add(new ColumnDefinition());
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var note = Text(subtitle, 12.5, "Dim");
            header.Children.Add(Column(4, Text(title, 20, bold: true), note));
            if (headerRight != null)
            {
                if (headerRight is FrameworkElement f) { f.Margin = new Thickness(20, 0, 0, 0); f.VerticalAlignment = VerticalAlignment.Center; }
                header.Children.Add(headerRight.At(1));
            }
            DockPanel.SetDock(header, Dock.Top);
            root.Children.Add(header);
            root.Children.Add(body);
            return root;
        }

        /// 一块卡片，里面若干行，行与行之间有细线。
        public static UIElement Section(string title, string footer, params UIElement[] rows)
        {
            var inner = new StackPanel();
            foreach (var row in rows.Where(r => r != null))
            {
                if (inner.Children.Count > 0)
                {
                    var line = new Border { Height = 1, Margin = new Thickness(14, 0, 14, 0) };
                    line.SetResourceReference(Border.BackgroundProperty, "Line");
                    line.Opacity = 0.6;
                    inner.Children.Add(line);
                }
                inner.Children.Add(new Border { Padding = new Thickness(14, 10, 14, 10), Child = row });
            }
            var card = new Border { CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Child = inner };
            card.SetResourceReference(Border.BackgroundProperty, "Card");
            card.SetResourceReference(Border.BorderBrushProperty, "Line");
            var note = footer == null ? null : Text(footer, 12, "Dim");
            if (note != null) note.Margin = new Thickness(2, 0, 0, 0);
            return Column(7, title == null ? null : Text(title, 13, bold: true), card, note);
        }

        /// 卡片里的一行：左边名称和说明，右边控件。
        public static UIElement Line(string title, string detail, UIElement control, UIElement icon = null)
        {
            var g = new Grid { MinHeight = 26 };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            g.ColumnDefinitions.Add(new ColumnDefinition());
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            if (icon != null)
            {
                g.Children.Add(new Border { Width = 28, Margin = new Thickness(0, 0, 12, 0), VerticalAlignment = VerticalAlignment.Center, Child = icon });
            }
            var label = Column(2, Text(title), detail == null ? null : Text(detail, 12, "Dim"));
            label.VerticalAlignment = VerticalAlignment.Center;
            g.Children.Add(label.At(1));
            if (control != null)
            {
                if (control is FrameworkElement f)
                {
                    var m = f.Margin; m.Left += 16; f.Margin = m;
                    f.VerticalAlignment = VerticalAlignment.Center;
                }
                g.Children.Add(control.At(2));
            }
            return g;
        }

        public static UIElement Tip(string mark, string text)
        {
            var g = new Grid();
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(20) });
            g.ColumnDefinitions.Add(new ColumnDefinition());
            var m = Text(mark, 13, "Dim");
            m.VerticalAlignment = VerticalAlignment.Top;
            g.Children.Add(m);
            g.Children.Add(Text(text).At(1));
            return g;
        }

        public static UIElement Tips(string title, params string[] tips) =>
            Section(title, null, tips.Select((t, i) => Tip((i + 1).ToString(), t)).ToArray());

        /// 一条带图标的状态或警告。color 用 Good、Warn、Bad。
        public static UIElement Status(string text, string color)
        {
            var g = new Grid();
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            g.ColumnDefinitions.Add(new ColumnDefinition());
            var icon = Glyph(color == "Good" ? Glyphs.Good : Glyphs.Warning, 14, color);
            icon.Margin = new Thickness(0, 0, 8, 0);
            g.Children.Add(icon);
            var t = Selectable(text, color);
            t.VerticalAlignment = VerticalAlignment.Center;
            g.Children.Add(t.At(1));
            return g;
        }

        // MARK: 菜单

        public static MenuItem Item(string title, Action onClick, bool isChecked = false, bool enabled = true)
        {
            var m = new MenuItem { Header = ButtonText(title), IsChecked = isChecked, IsEnabled = enabled };
            if (onClick != null) m.Click += (s, e) => { if (ReferenceEquals(e.OriginalSource, m)) onClick(); };
            return m;
        }

        public static string TitleOf(MenuItem item) => (item.Header as TextBlock)?.Text ?? item.Header as string;

        public static MenuItem Submenu(string title, IEnumerable<MenuItem> items)
        {
            var m = new MenuItem { Header = ButtonText(title) };
            foreach (var i in items) m.Items.Add(i);
            return m;
        }

        public static ContextMenu Menu(IEnumerable<object> items)
        {
            var menu = new ContextMenu { FontFamily = Theme.Font };
            foreach (var i in items.Where(i => i != null)) menu.Items.Add(i);
            return menu;
        }

        /// 在鼠标位置弹出菜单。
        public static void Popup(this ContextMenu menu, UIElement target)
        {
            menu.PlacementTarget = target;
            menu.Placement = PlacementMode.MousePoint;
            menu.IsOpen = true;
        }
    }
}
