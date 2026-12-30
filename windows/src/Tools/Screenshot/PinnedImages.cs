using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;

namespace Toolbox
{
    /// 贴在屏幕上的一张图：浮在所有窗口上面，拖动移动，滚轮缩放，按住 Ctrl 滚轮调透明度，双击或按 Esc 关闭。
    /// 大小和位置都按真实像素算，原大小时屏幕上的每个像素正好是截图里的一个像素。
    public sealed class PinnedImage : FloatingPanel
    {
        public readonly PinnedView View;
        public readonly Shot Shot;
        public AnnotationState State => View.State;
        /// 右键菜单里选了复制、保存，参数是带着标注的图。
        public Action<Shot> OnCopy, OnSave;
        public Action OnCloseAll;

        /// 先把按键交给它，返回 true 表示已处理。刚截完、还在等用户选怎么处理时用。
        public Func<Key, bool> KeyHandler;
        /// 刚截完、还没选怎么处理。这个阶段不让缩放，免得旁边的按钮条对不上位置。
        public bool Pending;

        private double zoom = 1, opacity = 1;

        public PinnedImage(Shot shot)
        {
            Shot = shot;
            ShowActivated = false;
            // 中文输入法开着时会先吃掉字母键，这里用不着打字。
            InputMethod.SetIsInputMethodEnabled(this, false);
            Content = View = new PinnedView(shot);
            // 松手，或者中途被别的窗口打断，都算这一笔画完了。
            View.LostMouseCapture += (s, e) => View.Release();
            DpiChanged += (s, e) => zoom *= e.NewDpi.DpiScaleX / e.OldDpi.DpiScaleX;
        }

        protected override bool RoundCorners => false;

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            // 直角，但要系统画的阴影，和下面的内容区分开。
            int square = 1, policy = 2;
            Native.DwmSetWindowAttribute(Handle, 33, ref square, 4);
            Native.DwmSetWindowAttribute(Handle, 2, ref policy, 4);
            var margins = new Native.MARGINS { b = 1 };
            Native.DwmExtendFrameIntoClientArea(Handle, ref margins);
        }

        /// 出现在截图原来的位置。不抢键盘焦点。
        public void ShowInPlace()
        {
            PrepareInPlace();
            Show();
            Place(Shot.Rect);
            // 缩放不同的副屏上，"缩放变了"的通知可能到显示时才来，会把下面这个数改掉。
            zoom = 1;
        }

        /// 建好窗口、摆到位，但还不显示。
        public void PrepareInPlace()
        {
            new WindowInteropHelper(this).EnsureHandle();
            // 第一次是挪到目标显示器，这时系统可能按新的缩放比例改动大小，所以再设一次。
            Place(Shot.Rect);
            Place(Shot.Rect);
            zoom = 1;
        }

        private void Place(RECT r) => Native.SetWindowPos(Handle, Native.HWND_TOPMOST, r.Left, r.Top, r.Width, r.Height, Native.SWP_NOACTIVATE);

        // MARK: 缩放和透明度

        /// 以中心为准缩放后的位置。
        public static RECT Zoomed(RECT now, int width, int height, double zoom)
        {
            int w = Math.Max(1, (int)Math.Round(width * zoom)), h = Math.Max(1, (int)Math.Round(height * zoom));
            int x = now.Left + (now.Width - w) / 2, y = now.Top + (now.Height - h) / 2;
            return new RECT(x, y, x + w, y + h);
        }

        private void SetZoom(double value)
        {
            // 系统不让窗口比整个桌面大太多，宽和高还是各自截断的。两边用同一个上限，图才不会被拉变形。
            zoom = Math.Min(value, Math.Min((double)Native.GetSystemMetrics(59) / Shot.Rect.Width, (double)Native.GetSystemMetrics(60) / Shot.Rect.Height));
            Place(Zoomed(PixelBounds, Shot.Rect.Width, Shot.Rect.Height, zoom));
        }

        /// 滚一格放大或缩小一成，来回滚能回到原样。经过原大小附近时停在原大小上，图才是清楚的。
        public static double NextZoom(double zoom, double notches)
        {
            double next = Math.Max(0.2, Math.Min(zoom * Math.Pow(1.1, notches), 5));
            return Math.Abs(next - 1) < 0.005 ? 1 : next;
        }

        private void SetOpacity(double value)
        {
            opacity = Math.Max(0.15, Math.Min(value, 1));
            SetWindowOpacity(opacity);
        }

        protected override void OnMouseWheel(MouseWheelEventArgs e)
        {
            e.Handled = true;
            if (Pending) return;
            double notches = e.Delta / 120.0;
            if ((Keyboard.Modifiers & ModifierKeys.Control) != 0) SetOpacity(opacity + notches * 0.06);
            else SetZoom(NextZoom(zoom, notches));
        }

        // MARK: 鼠标

        protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
        {
            e.Handled = true;
            if (View.Press(e.GetPosition(View), e.ClickCount)) { View.CaptureMouse(); return; }
            if (e.ClickCount == 2) Close();
            else if (e.ButtonState == MouseButtonState.Pressed) DragMove();
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            if (View.IsMouseCaptured) View.Drag(e.GetPosition(View));
        }

        protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e) => View.ReleaseMouseCapture();

        protected override void OnMouseRightButtonUp(MouseButtonEventArgs e)
        {
            e.Handled = true;
            Ui.Menu(MenuItems()).Popup(View);
        }

        public IEnumerable<object> MenuItems()
        {
            yield return Ui.Item("复制", () => OnCopy?.Invoke(View.Rendered()));
            yield return Ui.Item("保存到文件", () => OnSave?.Invoke(View.Rendered()));
            yield return new Separator();
            yield return Ui.Item("画箭头", () => State.Tool = AnnotationTool.Arrow, State.Tool == AnnotationTool.Arrow);
            yield return Ui.Item("画方框", () => State.Tool = AnnotationTool.Rectangle, State.Tool == AnnotationTool.Rectangle);
            yield return Ui.Item("打码", () => State.Tool = AnnotationTool.Mosaic, State.Tool == AnnotationTool.Mosaic);
            if (State.Tool != null) yield return Ui.Item("结束标注", () => State.Tool = null);
            if (State.Count > 0) yield return Ui.Item("撤销上一处标注", View.Undo);
            yield return Ui.Submenu("标注颜色", AnnotationStyles.ColorItems());
            yield return Ui.Submenu("标注粗细", AnnotationStyles.WidthItems());
            yield return new Separator();
            foreach (int percent in new[] { 100, 75, 50, 25 }) yield return Ui.Item($"透明度 {percent}%", () => SetOpacity(percent / 100.0));
            yield return Ui.Item("恢复原始大小", () => SetZoom(1));
            yield return new Separator();
            yield return Ui.Item("关闭", Close);
            yield return Ui.Item("关闭全部贴图", () => OnCloseAll?.Invoke());
        }

        // MARK: 按键

        protected override void OnPreviewKeyDown(KeyEventArgs e)
        {
            e.Handled = true;
            if (Keyboard.Modifiers == ModifierKeys.None && KeyHandler != null && KeyHandler(e.Key)) return;
            if (e.Key == Key.Z && Keyboard.Modifiers == ModifierKeys.Control) View.Undo();
            // 正在标注时，Esc 先退出标注；再按一次才关闭。
            else if (e.Key == Key.Escape && State.Tool != null) State.Tool = null;
            else if (e.Key == Key.Escape) Close();
            else e.Handled = false;
        }
    }

    /// 图片窗口里的内容：画出图片和标注，记着用户画了什么。
    public sealed class PinnedView : FrameworkElement
    {
        public readonly AnnotationState State = new AnnotationState();
        private readonly Shot shot;
        private readonly AnnotationRenderer renderer;
        private readonly List<Annotation> annotations = new List<Annotation>();
        /// 正在画、还没松手的那一处。
        private Annotation draft;
        private Point? start;
        /// 正在被拖着挪位置的是第几处；没有在挪时为 -1。
        private int moving = -1;
        private Point last;

        public PinnedView(Shot shot)
        {
            this.shot = shot;
            renderer = new AnnotationRenderer(shot);
            State.Changed += () => Cursor = State.Tool == null ? null : Cursors.Cross;
        }

        /// 一个图片像素在界面里占多大。
        private double ScaleX => RenderSize.Width / shot.Image.PixelWidth;
        private double ScaleY => RenderSize.Height / shot.Image.PixelHeight;

        protected override void OnRender(DrawingContext dc)
        {
            if (RenderSize.Width <= 0 || RenderSize.Height <= 0) return;
            double dpi = VisualTreeHelper.GetDpi(this).DpiScaleX;
            bool exact = Math.Abs(RenderSize.Width * dpi - shot.Image.PixelWidth) < 0.5 && Math.Abs(RenderSize.Height * dpi - shot.Image.PixelHeight) < 0.5;
            RenderOptions.SetBitmapScalingMode(this, exact ? BitmapScalingMode.NearestNeighbor : BitmapScalingMode.HighQuality);
            dc.DrawImage(shot.Image, new Rect(RenderSize));
            dc.PushTransform(new ScaleTransform(ScaleX, ScaleY));
            renderer.Draw(dc, draft == null ? annotations : annotations.Concat(new[] { draft }));
            dc.Pop();
            // 描一圈半透明的细边，贴在颜色相近的内容上时也能看出边界。
            double line = 1 / dpi;
            dc.DrawRectangle(null, new Pen(new SolidColorBrush(Color.FromArgb(70, 128, 128, 128)), line), new Rect(line / 2, line / 2, Math.Max(0, RenderSize.Width - line), Math.Max(0, RenderSize.Height - line)));
        }

        protected override void OnRenderSizeChanged(SizeChangedInfo info)
        {
            base.OnRenderSizeChanged(info);
            InvalidateVisual();
        }

        // 透明的地方也要能点到。
        protected override HitTestResult HitTestCore(PointHitTestParameters p) => new PointHitTestResult(this, p.HitPoint);

        private Point ToImage(Point p) => new Point(p.X / ScaleX, p.Y / ScaleY);

        /// 鼠标按下。返回 true 表示这次拖动是画标注或挪标注，不是移动整张图。
        public bool Press(Point at, int clicks)
        {
            var p = ToImage(at);
            if (clicks < 2)
            {
                // "离线多近算抓住"按屏幕上看到的距离算。后画的在上面，所以从后往前找。
                double tolerance = 6 * shot.Scale / Math.Max(0.01, ScaleX * VisualTreeHelper.GetDpi(this).DpiScaleX);
                moving = annotations.FindLastIndex(a => a.IsGrabbed(p, tolerance, State.Tool != null));
                last = p;
                if (moving >= 0) return true;
            }
            if (State.Tool == null) return false;
            start = p;
            return true;
        }

        public void Drag(Point at)
        {
            var p = ToImage(at);
            if (moving >= 0)
            {
                annotations[moving] = annotations[moving].Moved(p - last);
                last = p;
            }
            else if (start != null && State.Tool != null)
                draft = new Annotation(State.Tool.Value, start.Value, p, AnnotationStyles.Palette[AnnotationStyles.ColorIndex].Value,
                    AnnotationStyles.Widths[AnnotationStyles.WidthIndex].Value * shot.Scale);
            else return;
            InvalidateVisual();
        }

        public void Release()
        {
            moving = -1;
            start = null;
            if (draft?.IsVisible == true) annotations.Add(draft);
            draft = null;
            State.Count = annotations.Count;
            InvalidateVisual();
        }

        public void Undo()
        {
            if (annotations.Count == 0) return;
            moving = -1;
            annotations.RemoveAt(annotations.Count - 1);
            State.Count = annotations.Count;
            InvalidateVisual();
        }

        /// 带着标注的图。没有标注时就是原图，不多做一遍处理。
        public Shot Rendered() => renderer.Flatten(annotations);
    }
}
