using System;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Markup;
using System.Windows.Media;
using Microsoft.Win32;

namespace Toolbox
{
    /// 界面的颜色和控件样式。跟随系统的浅色、深色设置。
    public static class Theme
    {
        public static bool IsDark { get; private set; }
        private static ResourceDictionary styles;

        /// 第一次要显示窗口时才加载样式，只在托盘里待着时不占这份内存。
        public static void Load()
        {
            if (styles != null) return;
            using (var s = typeof(Theme).Assembly.GetManifestResourceStream("Theme.xaml"))
                styles = (ResourceDictionary)XamlReader.Load(s);
            Application.Current.Resources.MergedDictionaries.Add(styles);
            Apply(SystemIsDark());
        }

        public static void FollowSystem()
        {
            if (styles != null && SystemIsDark() != IsDark) Apply(SystemIsDark());
        }

        private static bool SystemIsDark()
        {
            using (var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
                return key?.GetValue("AppsUseLightTheme") is int v && v == 0;
        }

        public static void Apply(bool dark)
        {
            IsDark = dark;
            void Set(string name, string light, string darkColor)
            {
                var brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(dark ? darkColor : light));
                brush.Freeze();
                Application.Current.Resources[name] = brush;
            }
            Set("Window", "#F3F3F3", "#202020");
            Set("Card", "#FFFFFF", "#2B2B2B");
            Set("Popup", "#FCFCFC", "#2C2C2C");
            Set("Control", "#FDFDFD", "#373737");
            Set("Input", "#FFFFFF", "#1E1E1E");
            Set("Line", "#DCDCDC", "#424242");
            Set("Text", "#1B1B1B", "#F5F5F5");
            Set("Dim", "#666666", "#A8A8A8");
            Set("Hover", "#0F000000", "#14FFFFFF");
            Set("Pressed", "#1A000000", "#0AFFFFFF");
            Set("Selected", "#1F0067C0", "#334CC2FF");
            Set("Accent", "#0067C0", "#4CC2FF");
            Set("OnAccent", "#FFFFFF", "#00131F");
            Set("Good", "#0F7B0F", "#6CCB5F");
            Set("Warn", "#9D5D00", "#FCE100");
            Set("Bad", "#C42B1C", "#FF99A4");
            foreach (Window w in Application.Current.Windows) Decorate(w);
        }

        public static readonly FontFamily Font = new FontFamily("Segoe UI Variable Text, Segoe UI, Microsoft YaHei UI");

        /// 标题栏跟着深浅色走。
        public static void Decorate(Window w)
        {
            var h = new WindowInteropHelper(w).Handle;
            if (h == IntPtr.Zero) return;
            int dark = IsDark ? 1 : 0;
            Native.DwmSetWindowAttribute(h, 20, ref dark, 4);
        }
    }
}
