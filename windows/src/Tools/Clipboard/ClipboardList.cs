using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Toolbox
{
    /// 剪贴板历史列表的内容：搜索框、记录、底下一行提示。放在 ClipboardPanel 那个小窗口里。
    public sealed class ClipboardList
    {
        public readonly DockPanel Root = new DockPanel();
        public readonly TextBox Search;
        public readonly ListBox List;
        public Action<ClipboardItem> OnPaste;
        public Action<DevConversion> OnConvert;
        public Action<AICommand, ClipboardItem> OnRunAI;

        private readonly ClipboardStore store;
        private readonly TextBlock count = Ui.Text("", 12.5, "Dim");
        private readonly ContentControl empty = new ContentControl { Focusable = false };
        private ContextMenu menu;

        // 算过的转换和缩略图在列表打开期间留着复用，关掉列表就清空。
        private readonly Dictionary<string, List<DevConversion>> conversions = new Dictionary<string, List<DevConversion>>();
        private readonly Dictionary<string, BitmapSource> thumbnails = new Dictionary<string, BitmapSource>();

        public ClipboardList(ClipboardStore store)
        {
            this.store = store;
            Theme.Load();

            Search = Ui.Input("", "搜索剪贴板历史", _ => Refresh());
            Search.FontSize = 15;
            var glass = Ui.Glyph(Glyphs.Search, 15, "Dim");
            var top = new DockPanel { Margin = new Thickness(14, 10, 14, 10) };
            DockPanel.SetDock(glass, Dock.Left);
            DockPanel.SetDock(count, Dock.Right);
            Search.Margin = new Thickness(10, 0, 12, 0);
            foreach (var e in new UIElement[] { glass, count, Search }) top.Children.Add(e);

            var hint = Ui.Text("↑↓ 选择 · 回车粘贴 · Esc 关闭 · 右键更多操作", 12, "Dim");
            hint.HorizontalAlignment = HorizontalAlignment.Center;
            hint.Margin = new Thickness(0, 6, 0, 7);

            List = BuildList();
            var middle = new Grid();
            middle.Children.Add(List);
            middle.Children.Add(empty);

            foreach (var e in new[] { top, Line() }) { DockPanel.SetDock(e, Dock.Top); Root.Children.Add(e); }
            foreach (var e in new[] { hint, Line() }) { DockPanel.SetDock(e, Dock.Bottom); Root.Children.Add(e); }
            Root.Children.Add(middle);
            Root.PreviewKeyDown += OnKey;
        }

        private static FrameworkElement Line()
        {
            var line = new Border { Height = 1 };
            line.SetResourceReference(Border.BackgroundProperty, "Line");
            return line;
        }

        private ListBox BuildList()
        {
            // 公共样式里的列表是整个铺开的。这里换一个按条滚动的框，只给看得见的几条建界面，几百条也是一打开就有。
            var scroll = new FrameworkElementFactory(typeof(ScrollViewer));
            scroll.SetValue(ScrollViewer.CanContentScrollProperty, true);
            scroll.SetValue(UIElement.FocusableProperty, false);
            scroll.SetValue(Control.PaddingProperty, new Thickness(6));
            scroll.AppendChild(new FrameworkElementFactory(typeof(ItemsPresenter)));

            var row = new FrameworkElementFactory(typeof(ClipboardRow));
            row.SetValue(ClipboardRow.OwnerProperty, this);

            var container = new Style(typeof(ListBoxItem), (Style)Application.Current.FindResource(typeof(ListBoxItem)));
            // 键盘焦点一直留在搜索框里。
            container.Setters.Add(new Setter(UIElement.FocusableProperty, false));
            container.Setters.Add(new Setter(FrameworkElement.MarginProperty, new Thickness(0, 0, 0, 2)));

            var list = new ListBox
            {
                Focusable = false, ItemContainerStyle = container, ItemTemplate = new DataTemplate { VisualTree = row },
                Template = new ControlTemplate(typeof(ListBox)) { VisualTree = scroll },
            };
            VirtualizingPanel.SetIsVirtualizing(list, true);
            VirtualizingPanel.SetVirtualizationMode(list, VirtualizationMode.Recycling);
            VirtualizingPanel.SetScrollUnit(list, ScrollUnit.Pixel);
            return list;
        }

        // MARK: 内容

        public ClipboardItem Selected => List.SelectedItem as ClipboardItem;

        /// 每次打开列表时调用：清掉上次的搜索词，从第一条开始。
        public void Reset()
        {
            if (Search.Text.Length > 0) Search.Text = "";
            Refresh();
            Select(List.Items.Count > 0 ? (ClipboardItem)List.Items[0] : null);
        }

        /// 列表收起后不留图片在内存里。
        public void Release()
        {
            if (menu != null) menu.IsOpen = false;
            List.ItemsSource = null;
            conversions.Clear();
            thumbnails.Clear();
        }

        /// 按搜索词重新列一遍，置顶的排最前面。选中的那条还在就不变。
        public void Refresh()
        {
            var keyword = Search.Text.Trim();
            var matched = store.Items.Where(i => keyword.Length == 0 || (i.Text ?? "图片").IndexOf(keyword, StringComparison.OrdinalIgnoreCase) >= 0).ToList();
            var visible = matched.Where(i => i.IsPinned).Concat(matched.Where(i => !i.IsPinned)).ToList();

            var selected = Selected;
            int index = List.SelectedIndex;
            var scroll = VisualTreeHelper.GetChildrenCount(List) > 0 ? VisualTreeHelper.GetChild(List, 0) as ScrollViewer : null;
            double offset = scroll?.VerticalOffset ?? 0;
            List.ItemsSource = visible;
            if (visible.Contains(selected))
            {
                // 用户可能滚到了别处，正在置顶或删除另一条，不能把他拽回选中的那条。
                List.SelectedItem = selected;
                scroll?.ScrollToVerticalOffset(offset);
            }
            else
            {
                // 选中的那条刚被删掉时，选它原来位置上的下一条；是搜索换了内容，就回到第一条。
                bool deleted = selected != null && !store.Items.Contains(selected);
                Select(visible.ElementAtOrDefault(deleted ? Math.Min(index, visible.Count - 1) : 0));
            }

            count.Text = visible.Count + " 条";
            empty.Content = visible.Count > 0 ? null : EmptyNote(store.Items.Count == 0);
        }

        private static UIElement EmptyNote(bool nothing)
        {
            var note = Ui.Column(8, Ui.Glyph(Glyphs.Clipboard, 34, "Dim"), Ui.Text(nothing ? "还没有记录" : "没有找到", 16, bold: true),
                Ui.Text(nothing ? "复制一些文字或图片后，它们会出现在这里。" : "换个词试试。", 12.5, "Dim"));
            note.VerticalAlignment = VerticalAlignment.Center;
            foreach (FrameworkElement e in note.Children) e.HorizontalAlignment = HorizontalAlignment.Center;
            return note;
        }

        public void Select(ClipboardItem item)
        {
            List.SelectedItem = item;
            if (item != null) List.ScrollIntoView(item);
        }

        private void OnKey(object sender, KeyEventArgs e)
        {
            // 右键菜单开着时，这几个键归菜单用。正在用输入法拼字时 e.Key 是 ImeProcessed，不会走进下面的分支。
            if (IsMenuOpen) return;
            switch (e.Key)
            {
                case Key.Down: Move(1); break;
                case Key.Up: Move(-1); break;
                case Key.Enter: if (Selected != null) OnPaste?.Invoke(Selected); break;
                default: return;
            }
            e.Handled = true;
        }

        public void Move(int offset)
        {
            if (List.Items.Count > 0) Select((ClipboardItem)List.Items[Math.Max(0, Math.Min(List.SelectedIndex + offset, List.Items.Count - 1))]);
        }

        // MARK: 右键菜单

        public bool IsMenuOpen => menu != null && menu.IsOpen;
        public void CloseMenu() => menu.IsOpen = false;

        public void ShowMenu(ClipboardItem item)
        {
            Select(item);
            menu = Ui.Menu(MenuItems(item));
            // 挂在整个列表上而不是这一行上，菜单里的点击才不会又传给这一行、当成"粘贴"。
            menu.Popup(Root);
        }

        public IEnumerable<object> MenuItems(ClipboardItem item)
        {
            yield return Ui.Item("粘贴", () => OnPaste?.Invoke(item));
            yield return Ui.Item(item.IsPinned ? "取消置顶" : "置顶", () => store.TogglePin(item));
            if (!item.IsImage)
                yield return Ui.Submenu("让 AI 处理", AISettings.Shared.Commands.Select(c => Ui.Item(c.Name, () => OnRunAI?.Invoke(c, item))));
            if (conversions.TryGetValue(item.Id, out var list) && list.Count > 0)
            {
                yield return new Separator();
                foreach (var c in list) yield return Ui.Item(c.Title, () => OnConvert?.Invoke(c));
            }
            yield return new Separator();
            yield return Ui.Item("删除", () => store.Remove(item));
        }

        public void TogglePin(ClipboardItem item) => store.TogglePin(item);
        public void Remove(ClipboardItem item) => store.Remove(item);

        // MARK: 转换和缩略图，用到时才算

        /// 已经有结果时当场交给 use；否则在后台算好再交。
        public void LoadConversions(ClipboardItem item, Action<List<DevConversion>> use)
        {
            if (conversions.TryGetValue(item.Id, out var known)) use(known);
            // 短的一眨眼就算完，当场给，按钮不会晚一拍才冒出来。
            else if (item.Text.Length < 4000) use(conversions[item.Id] = Convert(item.Text));
            else Later(() => Convert(item.Text), conversions, item.Id, use);
        }

        /// 剪贴板里什么怪内容都可能有，而且会一直留在历史里。识别出错顶多没有按钮，不能让列表从此打不开。
        private static List<DevConversion> Convert(string text)
        {
            try { return DevTools.Conversions(text); }
            catch (Exception e)
            {
                Log.Info("识别剪贴板文字出错：" + e.GetType().Name);
                return new List<DevConversion>();
            }
        }

        public void LoadThumbnail(ClipboardItem item, Action<BitmapSource> use)
        {
            if (thumbnails.TryGetValue(item.Id, out var known)) use(known);
            else Later(() => Thumbnail(item), thumbnails, item.Id, use);
        }

        private static async void Later<T>(Func<T> work, Dictionary<string, T> cache, string id, Action<T> use) where T : class
        {
            var result = await Task.Run(work);
            if (result == null) return;
            cache[id] = result;
            use(result);
        }

        public const double ThumbnailWidth = 140, ThumbnailHeight = 60;

        /// 让系统直接解码出一张小图，不把整张大图放进内存。按 200% 缩放的屏幕留够像素。
        private static BitmapSource Thumbnail(ClipboardItem item)
        {
            try
            {
                // 允许别处同时删它：读到一半时用户可能正好删掉这一条。
                using (var file = new FileStream(ClipboardStore.PathOf(item), FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete))
                {
                    var image = new BitmapImage();
                    image.BeginInit();
                    image.CacheOption = BitmapCacheOption.OnLoad;
                    image.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;
                    if (item.Width * ThumbnailHeight > item.Height * ThumbnailWidth) image.DecodePixelWidth = Math.Min(item.Width, (int)ThumbnailWidth * 2);
                    else image.DecodePixelHeight = Math.Min(item.Height, (int)ThumbnailHeight * 2);
                    image.StreamSource = file;
                    image.EndInit();
                    image.Freeze();
                    return image;
                }
            }
            catch (Exception e) when (e is IOException || e is UnauthorizedAccessException || e is NotSupportedException || e is FileFormatException || e is ArgumentException || e is System.Runtime.InteropServices.COMException)
            {
                return null;
            }
        }
    }

    /// 列表里的一行。滚动时同一行会被拿去显示别的记录，所以内容都在 Bind 里重新填。
    public sealed class ClipboardRow : Border
    {
        public static readonly DependencyProperty OwnerProperty = DependencyProperty.Register("Owner", typeof(ClipboardList), typeof(ClipboardRow),
            new PropertyMetadata((d, e) => ((ClipboardRow)d).BindIfReady()));
        private ClipboardList Owner => (ClipboardList)GetValue(OwnerProperty);

        private readonly TextBlock pin = Ui.Glyph(Glyphs.Pin, 12, "Warn"), text = Ui.Text(""), size = Ui.Text("", 12.5, "Dim");
        private readonly Image picture = new Image { MaxWidth = ClipboardList.ThumbnailWidth, MaxHeight = ClipboardList.ThumbnailHeight, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly };
        private readonly TextBlock placeholder = Ui.Glyph(Glyphs.Picture, 18, "Dim");
        private readonly StackPanel imagePart, converters = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        private readonly Button pinButton, deleteButton;
        private static Style actionsStyle;
        private ClipboardItem item;
        private bool pressed;

        public ClipboardRow()
        {
            Background = Brushes.Transparent;
            Padding = new Thickness(8, 6, 8, 6);
            MinHeight = 34;

            pin.Margin = new Thickness(0, 0, 8, 0);
            // 最多显示两行。
            text.LineHeight = 18;
            text.LineStackingStrategy = LineStackingStrategy.BlockLineHeight;
            text.MaxHeight = 36;
            text.TextTrimming = TextTrimming.CharacterEllipsis;
            size.TextWrapping = TextWrapping.NoWrap;
            imagePart = Ui.Row(0, placeholder, picture, size);
            size.Margin = new Thickness(8, 0, 0, 0);

            pinButton = Action(Glyphs.Pin, () => Owner.TogglePin(item));
            deleteButton = Action(Glyphs.Delete, () => Owner.Remove(item));
            deleteButton.ToolTip = "删除这一条";
            System.Windows.Automation.AutomationProperties.SetName(deleteButton, "删除这一条");
            var actions = Ui.Row(0, pinButton, deleteButton);
            actions.Style = actionsStyle ?? (actionsStyle = ShownWhenActive());
            actions.Margin = new Thickness(4, -3, 0, -3);

            var grid = new Grid();
            foreach (var width in new[] { GridLength.Auto, new GridLength(1, GridUnitType.Star), GridLength.Auto, GridLength.Auto }) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = width });
            foreach (var e in new UIElement[] { pin, text.At(1), imagePart.At(1), converters.At(2), actions.At(3) }) grid.Children.Add(e);
            Child = grid;
            DataContextChanged += (s, e) => BindIfReady();
        }

        /// 要显示的记录和所属的列表是先后填进来的，次序不定，齐了才能用。
        private void BindIfReady() { if (Owner != null && DataContext is ClipboardItem i) Bind(i); }

        private static Button Action(string icon, Action onClick)
        {
            var b = Ui.Button(null, onClick, "Flat", icon);
            // 点按钮不能把键盘焦点从搜索框带走，否则接着按回车就成了再点一次按钮。
            b.Focusable = false;
            return b;
        }

        /// 选中这一行，或鼠标放在上面时才显示。
        private static Style ShownWhenActive()
        {
            var style = new Style(typeof(StackPanel));
            style.Setters.Add(new Setter(VisibilityProperty, Visibility.Collapsed));
            foreach (var property in new[] { "IsSelected", "IsMouseOver" })
            {
                var trigger = new DataTrigger { Binding = new Binding(property) { RelativeSource = new RelativeSource(RelativeSourceMode.FindAncestor, typeof(ListBoxItem), 1) }, Value = true };
                trigger.Setters.Add(new Setter(VisibilityProperty, Visibility.Visible));
                style.Triggers.Add(trigger);
            }
            style.Seal();
            return style;
        }

        private static Visibility When(bool show) => show ? Visibility.Visible : Visibility.Collapsed;

        private void Bind(ClipboardItem next)
        {
            item = next;
            pin.Visibility = When(item.IsPinned);
            ((TextBlock)pinButton.Content).Text = item.IsPinned ? Glyphs.Unpin : Glyphs.Pin;
            pinButton.ToolTip = item.IsPinned ? "取消置顶" : "置顶";
            System.Windows.Automation.AutomationProperties.SetName(pinButton, (string)pinButton.ToolTip);
            text.Visibility = When(!item.IsImage);
            imagePart.Visibility = When(item.IsImage);
            converters.Children.Clear();
            ShowPicture(null);

            // 后台算完时，这一行可能已经改去显示别的记录了，要再核对一次。
            if (item.IsImage)
            {
                size.Text = item.Width > 0 ? $"图片 {item.Width} × {item.Height}" : "图片";
                Owner.LoadThumbnail(next, image => { if (item == next) ShowPicture(image); });
            }
            else
            {
                text.Text = item.Preview;
                Owner.LoadConversions(next, list => { if (item == next) ShowConversions(list); });
            }
        }

        private void ShowPicture(BitmapSource image)
        {
            picture.Source = image;
            picture.Visibility = When(image != null);
            placeholder.Visibility = When(image == null);
        }

        private void ShowConversions(List<DevConversion> list)
        {
            foreach (var c in list)
            {
                var b = Ui.Button(c.Title, () => Owner.OnConvert?.Invoke(c));
                b.Focusable = false;
                b.FontSize = 12;
                b.Padding = new Thickness(8, 2, 8, 2);
                b.Margin = new Thickness(6, 0, 0, 0);
                converters.Children.Add(b);
            }
        }

        // 按下和松开都在这一行上才算点了它。行里的按钮自己会接走点击，传不到这里。
        protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e) { pressed = true; base.OnMouseLeftButtonDown(e); }
        protected override void OnMouseLeave(MouseEventArgs e) { pressed = false; base.OnMouseLeave(e); }

        protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
        {
            if (pressed) Owner.OnPaste?.Invoke(item);
            pressed = false;
        }

        protected override void OnMouseRightButtonUp(MouseButtonEventArgs e)
        {
            e.Handled = true;
            Owner.ShowMenu(item);
        }
    }
}
