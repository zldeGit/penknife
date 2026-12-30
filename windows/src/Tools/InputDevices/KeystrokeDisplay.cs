using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;

namespace Toolbox
{
    /// 记着哪些修饰键按着，决定一次按键显示成什么。按键只用来显示，不保存、不写日志。
    public sealed class KeyTracker
    {
        private static readonly int[] modifierKeys = { 0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0x5B, 0x5C };
        private readonly HashSet<int> held = new HashSet<int>();
        private volatile bool showsAllKeys;

        /// true：普通打字也显示。false：只显示组合键和回车、方向键这类功能键。
        public bool ShowsAllKeys { get => showsAllKeys; set => showsAllKeys = value; }

        /// 开始监听时调用。这时手里可能正按着打开它的那组快捷键。
        public void Reset(Func<int, bool> isDown)
        {
            held.Clear();
            held.UnionWith(modifierKeys.Where(isDown));
        }

        /// flags：1 是松开，2 是"扩展键"，用来分左右。返回要显示的文字，不该显示时返回 null。
        /// isDown 能查时用来核对修饰键：按 Win + L 锁屏后松开的消息收不到，不核对的话 Win 会一直算按着，
        /// 解锁后打的每个字都会被当成组合键显示出来。
        public string Handle(int key, int scan, int flags, Func<int, bool> isDown)
        {
            bool up = (flags & 1) != 0, extended = (flags & 2) != 0;
            // 0xFF 是一些键附带的多余数据；带扩展标记的 Shift 是键盘为方向键补发的，用户并没有按。
            if (key == 0 || key >= 0xFF || key == 0x10 && extended) return null;
            if (key == 0x10) key = scan == 0x36 ? 0xA1 : 0xA0;
            else if (key == 0x11) key = extended ? 0xA3 : 0xA2;
            else if (key == 0x12) key = extended ? 0xA5 : 0xA4;
            if (KeyCombo.IsModifier(key))
            {
                if (up) held.Remove(key); else held.Add(key);
                return null;
            }
            if (up) return null;
            if (isDown != null) held.RemoveWhere(k => !isDown(k));
            return Text(key, Modifiers, showsAllKeys);
        }

        public Mods Modifiers => held.Aggregate(Mods.None, (sum, k) =>
            sum | (k <= 0x5C ? Mods.Win : k <= 0xA1 ? Mods.Shift : k <= 0xA3 ? Mods.Ctrl : Mods.Alt));

        public static string Text(int key, Mods modifiers, bool showsAllKeys)
        {
            // 0xE7、0xE8 不是真的键：前者用来直接送文字，后者是 Penknife 自己用的空按键。
            if (key == 0xE7 || key == 0xE8) return null;
            bool combination = (modifiers & (Mods.Ctrl | Mods.Alt | Mods.Win)) != 0;
            return showsAllKeys || combination || IsSpecial(key) ? new KeyCombo(key, modifiers).DisplayString : null;
        }

        /// 退格、Tab、回车、Esc，翻页、Home、End、方向键，截屏键、Insert、Delete，F1～F24。
        private static bool IsSpecial(int key) =>
            key == 0x08 || key == 0x09 || key == 0x0D || key == 0x1B || (key >= 0x21 && key <= 0x28)
            || (key >= 0x2C && key <= 0x2E) || (key >= 0x70 && key <= 0x87);
    }

    /// 一排按键，新的加在右边。
    public sealed class KeyStrip : StackPanel
    {
        public const int MaxKeys = 8;

        public KeyStrip()
        {
            Orientation = Orientation.Horizontal;
            HorizontalAlignment = HorizontalAlignment.Center;
            VerticalAlignment = VerticalAlignment.Center;
        }

        /// 超过 8 个，或者总宽度放不下时，去掉最早的。
        public void Add(string text, double width)
        {
            Children.Add(new Border
            {
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(14, 8, 14, 8),
                Margin = new Thickness(4, 0, 4, 0),
                Background = new SolidColorBrush(Color.FromArgb(191, 0, 0, 0)),
                Child = new TextBlock { Text = text, FontSize = 26, FontWeight = FontWeights.SemiBold, Foreground = Brushes.White },
            });
            while (Children.Count > MaxKeys || Children.Count > 1 && WidthNeeded() > width) Children.RemoveAt(0);
        }

        private double WidthNeeded()
        {
            double sum = 0;
            foreach (UIElement child in Children)
            {
                child.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
                sum += child.DesiredSize.Width;
            }
            return sum;
        }
    }

    /// 把按下的键显示在屏幕下方，录屏、演示时用。没有按键时连窗口都不留。只在界面线程上使用。
    public sealed class KeystrokeDisplay
    {
        private readonly DispatcherTimer timer;
        private FloatingPanel panel;
        private double width;

        public KeyStrip Strip { get; private set; }

        public KeystrokeDisplay()
        {
            timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1.8) };
            timer.Tick += (s, e) => Hide();
        }

        public void Show(string text)
        {
            if (panel == null) Open();
            Strip.Add(text, width);
            timer.Stop();
            timer.Start();
        }

        public void Hide()
        {
            timer.Stop();
            panel?.Close();
            panel = null;
            Strip = null;
        }

        /// 显示在鼠标所在的那块屏幕，下方居中。
        private void Open()
        {
            var display = Displays.AtCursor();
            width = Math.Min(1200, display.Work.Width / display.Scale - 40);
            Strip = new KeyStrip();
            panel = new FloatingPanel(takesFocus: false, clickThrough: true)
            {
                AllowsTransparency = true, Background = Brushes.Transparent, Width = width, Height = 80, Content = Strip,
            };
            if (InputDevicesTool.Passive) return;
            panel.ShowOn(display, (size, area) =>
                new POINT(area.Left + (area.Width - size.cx) / 2, area.Bottom - size.cy - (int)(60 * display.Scale)));
        }
    }
}
