using System;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;

namespace Toolbox
{
    /// 截完图后用户可以选的几件事。选了之后，"刚截完、等用户决定"这个阶段就结束了。
    public enum CaptureAction { Copy, Pin, Save, ExtractText, AskAI, Cancel }

    /// 截完图后贴在图旁边的一条按钮，跟着图一起移动。
    public sealed class CaptureBar : FloatingPanel
    {
        private readonly Func<Key, bool> onKey;
        private PinnedImage image;
        private RECT last;

        public CaptureBar(AnnotationState state, Action<CaptureAction> act, Action undo, Func<Key, bool> onKey)
        {
            this.onKey = onKey;
            InputMethod.SetIsInputMethodEnabled(this, false);
            Content = Build(state, act, undo);
        }

        public void ShowBeside(PinnedImage pin)
        {
            image = pin;
            // 归图片窗口所有的窗口总在它上面，点了图片也不会被盖住。
            Owner = pin;
            last = pin.PixelBounds;
            var display = Displays.ForRect(last);
            ShowOn(display, (size, area) => Position(last, size, area, (int)Math.Round(8 * display.Scale)));
            pin.LocationChanged += Follow;
        }

        private void Follow(object sender, EventArgs e)
        {
            var now = image.PixelBounds;
            var own = PixelBounds;
            Native.SetWindowPos(Handle, IntPtr.Zero, own.Left + now.Left - last.Left, own.Top + now.Top - last.Top, 0, 0, Native.SWP_NOSIZE | Native.SWP_NOZORDER | Native.SWP_NOACTIVATE);
            last = now;
        }

        protected override void OnClosed(EventArgs e)
        {
            if (image != null) image.LocationChanged -= Follow;
            // 按钮条的内容听着"颜色粗细变了"，不清掉就会一直留在内存里。
            Content = null;
            base.OnClosed(e);
        }

        /// 优先放在图的正下方、右边对齐；下面没地方就放上面；上下都没地方就放在图内的右下角。
        public static POINT Position(RECT anchor, Native.SIZE size, RECT area, int gap)
        {
            int y = anchor.Bottom + gap;
            if (y + size.cy > area.Bottom) y = anchor.Top - gap - size.cy;
            if (y < area.Top) y = anchor.Bottom - gap - size.cy;
            return new POINT(Math.Max(area.Left + gap, Math.Min(anchor.Right - size.cx, area.Right - size.cx - gap)),
                Math.Max(area.Top, Math.Min(y, area.Bottom - size.cy)));
        }

        protected override void OnPreviewKeyDown(KeyEventArgs e)
        {
            if (Keyboard.Modifiers == ModifierKeys.None && onKey(e.Key)) e.Handled = true;
            else base.OnPreviewKeyDown(e);
        }

        /// 按钮条和图片窗口都认的那几个键。返回 true 表示已处理。
        public static bool HandleKey(Key key, AnnotationState state, Action<CaptureAction> act, Action undo)
        {
            switch (key)
            {
                case Key.C: act(CaptureAction.Copy); break;
                case Key.T: act(CaptureAction.Pin); break;
                case Key.S: act(CaptureAction.Save); break;
                case Key.O: act(CaptureAction.ExtractText); break;
                case Key.Q: act(CaptureAction.AskAI); break;
                case Key.A: state.Toggle(AnnotationTool.Arrow); break;
                case Key.R: state.Toggle(AnnotationTool.Rectangle); break;
                case Key.M: state.Toggle(AnnotationTool.Mosaic); break;
                case Key.Z: undo(); break;
                case Key.Escape:
                    // 正在标注时，Esc 先退出标注；没在标注才是放弃这张图。
                    if (state.Tool != null) state.Tool = null;
                    else act(CaptureAction.Cancel);
                    break;
                default: return false;
            }
            return true;
        }

        /// 越常用的越靠右：截图一般从左上往右下拖，松手时鼠标在右下角，按钮条的右端正好贴着那里。
        public static FrameworkElement Build(AnnotationState state, Action<CaptureAction> act, Action undo)
        {
            var undoButton = Ui.Button(null, undo, "Flat", Glyphs.Undo, "撤销上一处标注（Z）");
            var tools = new[]
            {
                Tool(state, AnnotationTool.Mosaic, Ui.Glyph(Glyphs.Mosaic), "打码：把一块区域变成色块（M），再点一次结束"),
                Tool(state, AnnotationTool.Rectangle, Ui.Glyph(Glyphs.Square), "画方框（R），再点一次结束"),
                Tool(state, AnnotationTool.Arrow, ArrowIcon(), "画箭头（A），再点一次结束"),
            };

            Button width = null, color = null;
            width = Ui.Button(null, () => Open(width, AnnotationStyles.WidthItems()), "Flat");
            var lines = new StackPanel { Width = 14, VerticalAlignment = VerticalAlignment.Center };
            foreach (var h in new[] { 1, 2, 4 })
            {
                var line = new Rectangle { Height = h, Margin = new Thickness(0, 1.5, 0, 1.5) };
                line.SetResourceReference(Shape.FillProperty, "Text");
                lines.Children.Add(line);
            }
            width.Content = lines;
            color = Ui.Button(null, () => Open(color, AnnotationStyles.ColorItems()), "Flat");
            var dot = new Ellipse { Width = 14, Height = 14, StrokeThickness = 1 };
            dot.SetResourceReference(Shape.StrokeProperty, "Dim");
            color.Content = dot;

            void Refresh()
            {
                undoButton.IsEnabled = state.Count > 0;
                foreach (var t in tools) t.IsChecked = Equals(t.Tag, state.Tool);
                var chosen = AnnotationStyles.Palette[AnnotationStyles.ColorIndex];
                dot.Fill = new SolidColorBrush(chosen.Value);
                SetTip(color, $"箭头和方框的颜色（现在是{chosen.Key}）");
                SetTip(width, $"箭头和方框的粗细（现在是{AnnotationStyles.Widths[AnnotationStyles.WidthIndex].Key}）");
            }
            Refresh();

            var row = Ui.Row(2,
                Ui.Button("取消", () => act(CaptureAction.Cancel), "Flat", tip: "放弃这张图（Esc）"),
                Divider(), undoButton, width, color, tools[0], tools[1], tools[2],
                Divider(),
                Ui.Button("问 AI", () => act(CaptureAction.AskAI), "Flat", Glyphs.Spark, "把这张图发给 AI（Q）"),
                Ui.Button("文字", () => act(CaptureAction.ExtractText), "Flat", Glyphs.Text, "把图里的文字提取出来（O）"),
                Divider(),
                Ui.Button("保存", () => act(CaptureAction.Save), "Flat", Glyphs.Save, "保存到 图片\\截图（S）"),
                Ui.Button("贴图", () => act(CaptureAction.Pin), "Flat", Glyphs.Pin, "留在屏幕上（T）"),
                Ui.Button("复制", () => act(CaptureAction.Copy), "Flat", Glyphs.Copy, "复制到剪贴板（C）"));
            row.Margin = new Thickness(6);
            row.Loaded += (s, e) => { state.Changed += Refresh; AnnotationStyles.Changed += Refresh; };
            row.Unloaded += (s, e) => { state.Changed -= Refresh; AnnotationStyles.Changed -= Refresh; };
            return row;
        }

        private static void SetTip(FrameworkElement e, string tip)
        {
            e.ToolTip = tip;
            System.Windows.Automation.AutomationProperties.SetName(e, tip);
        }

        private static ToggleButton Tool(AnnotationState state, AnnotationTool tool, UIElement icon, string tip)
        {
            var b = new ToggleButton { Tag = tool, Content = icon };
            b.SetResourceReference(StyleProperty, "FlatToggle");
            SetTip(b, tip);
            b.Click += (s, e) => state.Toggle(tool);
            return b;
        }

        /// 图标字体里没有斜着的单箭头，自己画一个。颜色跟着按钮走。
        private static UIElement ArrowIcon()
        {
            var p = new Path { Data = Geometry.Parse("M1,13 L13,1 M5,1 L13,1 L13,9"), StrokeThickness = 1.4, Width = 14, Height = 14 };
            p.SetBinding(Shape.StrokeProperty, new System.Windows.Data.Binding("Foreground") { RelativeSource = new System.Windows.Data.RelativeSource(System.Windows.Data.RelativeSourceMode.FindAncestor, typeof(Control), 1) });
            return p;
        }

        private static UIElement Divider()
        {
            var line = new Border { Width = 1, Height = 18, Margin = new Thickness(4, 0, 4, 0) };
            line.SetResourceReference(Border.BackgroundProperty, "Line");
            return line;
        }

        private static void Open(Button target, System.Collections.Generic.IEnumerable<MenuItem> items)
        {
            var menu = Ui.Menu(items.Cast<object>());
            menu.PlacementTarget = target;
            menu.Placement = PlacementMode.Bottom;
            menu.IsOpen = true;
        }
    }
}
