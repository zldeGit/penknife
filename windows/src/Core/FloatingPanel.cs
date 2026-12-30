using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;

namespace Toolbox
{
    /// 浮在其他应用上面的小窗口，没有标题栏，不出现在任务栏和 Alt+Tab 里。
    public class FloatingPanel : Window
    {
        /// 用户按了 Esc 要做什么。
        public Action OnCancel;

        private readonly bool takesFocus, clickThrough;

        /// takesFocus：能不能接收按键。clickThrough：鼠标是否穿透它。
        public FloatingPanel(bool takesFocus = true, bool clickThrough = false)
        {
            Theme.Load();
            this.takesFocus = takesFocus;
            this.clickThrough = clickThrough;
            WindowStyle = WindowStyle.None;
            ResizeMode = ResizeMode.NoResize;
            ShowInTaskbar = false;
            Topmost = true;
            ShowActivated = takesFocus;
            WindowStartupLocation = WindowStartupLocation.Manual;
            FontFamily = Theme.Font;
            FontSize = 13;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            SetResourceReference(BackgroundProperty, "Popup");
            SetResourceReference(ForegroundProperty, "Text");
        }

        public IntPtr Handle => new WindowInteropHelper(this).Handle;

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            HwndSource.FromHwnd(Handle).AddHook(KeepLayered);
            long ex = (long)Native.GetWindowLongPtr(Handle, Native.GWL_EXSTYLE) | Native.WS_EX_TOOLWINDOW;
            if (!takesFocus) ex |= Native.WS_EX_NOACTIVATE;
            if (clickThrough) ex |= Native.WS_EX_TRANSPARENT | Native.WS_EX_LAYERED;
            Native.SetWindowLongPtr(Handle, Native.GWL_EXSTYLE, new IntPtr(ex));
            if (clickThrough && !AllowsTransparency) SetWindowOpacity(1);
            if (!AllowsTransparency && RoundCorners)
            {
                // 圆角和阴影都由系统来画。
                int round = 2, policy = 2;
                Native.DwmSetWindowAttribute(Handle, 33, ref round, 4);
                Native.DwmSetWindowAttribute(Handle, 2, ref policy, 4);
                var margins = new Native.MARGINS { b = 1 };
                Native.DwmExtendFrameIntoClientArea(Handle, ref margins);
            }
            Theme.Decorate(this);
        }

        /// 界面框架会把别处加上的"分层窗口"标志强行去掉，而整体透明度和鼠标穿透都要靠这个标志，所以抢在它前面把这条消息接下来。
        private static IntPtr KeepLayered(IntPtr h, int message, IntPtr w, IntPtr l, ref bool handled)
        {
            if (message == 0x007C && (int)w == Native.GWL_EXSTYLE) handled = true;
            return IntPtr.Zero;
        }

        /// 整个窗口的不透明度，0～1。
        public void SetWindowOpacity(double value)
        {
            long ex = (long)Native.GetWindowLongPtr(Handle, Native.GWL_EXSTYLE);
            if ((ex & Native.WS_EX_LAYERED) == 0) Native.SetWindowLongPtr(Handle, Native.GWL_EXSTYLE, new IntPtr(ex | Native.WS_EX_LAYERED));
            if (!Native.SetLayeredWindowAttributes(Handle, 0, (byte)Math.Round(value * 255), 2)) Log.Info("设置窗口透明度失败");
        }

        protected virtual bool RoundCorners => true;

        protected override void OnPreviewKeyDown(KeyEventArgs e)
        {
            if (e.Key == Key.Escape && OnCancel != null)
            {
                e.Handled = true;
                OnCancel();
                return;
            }
            base.OnPreviewKeyDown(e);
        }

        /// 窗口所在显示器的缩放比例。
        public double Scale => VisualTreeHelper.GetDpi(this).DpiScaleX;

        /// 显示在指定显示器上。大小由内容决定（或用已设好的 Width、Height），位置由 place 按真实像素算出。
        public void ShowOn(Display display, Func<Native.SIZE, RECT, POINT> place)
        {
            var helper = new WindowInteropHelper(this);
            // 要在建窗口之前看有没有指定大小：一建好，界面框架就会把系统给的默认大小填进 Width、Height。
            if (helper.Handle == IntPtr.Zero) { fitsWidth = double.IsNaN(Width); fitsHeight = double.IsNaN(Height); }
            helper.EnsureHandle();
            // 先挪到目标显示器，窗口才会按那块显示器的缩放比例排版。
            Native.SetWindowPos(Handle, IntPtr.Zero, display.Work.Left + 1, display.Work.Top + 1, 0, 0, Native.SWP_NOSIZE | Native.SWP_NOZORDER | Native.SWP_NOACTIVATE);
            var size = PixelSize(display);
            var at = place(size, display.Work);
            Native.SetWindowPos(Handle, IntPtr.Zero, at.X, at.Y, size.cx, size.cy, Native.SWP_NOZORDER | Native.SWP_NOACTIVATE);
            if (!IsVisible) Show();
            Native.SetWindowPos(Handle, Native.HWND_TOPMOST, at.X, at.Y, size.cx, size.cy, Native.SWP_NOACTIVATE);
            if (takesFocus)
            {
                FrontWindow.Activate(Handle);
                Activate();
            }
        }

        /// 宽、高有没有交给内容决定。
        private bool fitsWidth, fitsHeight;

        private Native.SIZE PixelSize(Display display)
        {
            double w = Width, h = Height;
            if (fitsWidth || fitsHeight)
            {
                var content = (FrameworkElement)Content;
                content.Measure(new Size(fitsWidth ? double.PositiveInfinity : w, fitsHeight ? double.PositiveInfinity : h));
                if (fitsWidth) w = content.DesiredSize.Width;
                if (fitsHeight) h = content.DesiredSize.Height;
            }
            return new Native.SIZE((int)Math.Ceiling(w * display.Scale), (int)Math.Ceiling(h * display.Scale));
        }

        public RECT PixelBounds
        {
            get { Native.GetWindowRect(Handle, out var r); return r; }
        }

        /// 贴着某个区域放：优先右边，放不下放左边，再放不下放下面；最后保证不超出屏幕。
        public static POINT Beside(RECT anchor, Native.SIZE size, RECT area, int gap)
        {
            int x = anchor.Right + gap, y = anchor.Top;
            if (x + size.cx > area.Right) x = anchor.Left - gap - size.cx;
            if (x < area.Left) { x = anchor.Left; y = anchor.Bottom + gap; }
            return Clamp(x, y, size, area, gap);
        }

        public static POINT Clamp(int x, int y, Native.SIZE size, RECT area, int gap) => new POINT(
            Math.Max(area.Left + gap, Math.Min(x, area.Right - size.cx - gap)),
            Math.Max(area.Top + gap, Math.Min(y, area.Bottom - size.cy - gap)));

        /// 没有指定位置时，贴着鼠标放。
        public static RECT CursorAnchor()
        {
            Native.GetCursorPos(out var p);
            return new RECT(p.X, p.Y, p.X + 1, p.Y + 1);
        }
    }

    /// 屏幕下方出现一两秒就自动消失的一行提示，例如"已复制到剪贴板"。
    public static class Toast
    {
        private static FloatingPanel panel;
        private static System.Windows.Threading.DispatcherTimer timer;
        /// 测试时换成别的去处。
        public static Action<string> Sink;

        public static void Show(string text, double seconds = 1.6)
        {
            if (Sink != null) { Sink(text); return; }
            if (Application.Current == null) return;
            Close();
            var label = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, MaxWidth = 420, Margin = new Thickness(18, 11, 18, 11), FontSize = 13.5 };
            panel = new FloatingPanel(takesFocus: false, clickThrough: true) { Content = label };
            panel.ShowOn(Displays.AtCursor(), (size, area) =>
                new POINT(area.Left + (area.Width - size.cx) / 2, area.Bottom - size.cy - (int)(area.Height * 0.08)));
            timer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(seconds) };
            timer.Tick += (s, e) => Close();
            timer.Start();
        }

        /// 马上收起。截图前要用，免得把提示截进画面。
        public static void Close()
        {
            timer?.Stop();
            timer = null;
            panel?.Close();
            panel = null;
        }
    }
}
