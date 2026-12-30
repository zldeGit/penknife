using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Toolbox
{
    /// 在图上做标注的几种工具：画箭头、画方框、打码（把一块区域变成一格一格的色块）。
    public enum AnnotationTool { Arrow, Rectangle, Mosaic }

    /// 画在图上的一处标注。坐标是图片的像素，原点在左上角；贴图放大缩小后，标注跟着图片一起缩放。
    /// 颜色和粗细在画下去时就定了，之后再改设置只影响新画的。
    public sealed class Annotation
    {
        public readonly AnnotationTool Tool;
        public readonly Point From, To;
        public readonly Color Color;
        /// 线宽，已经按截图时的显示器缩放比例放大过。
        public readonly double Width;

        public Annotation(AnnotationTool tool, Point from, Point to, Color color, double width)
        {
            Tool = tool;
            From = from;
            To = to;
            Color = color;
            Width = width;
        }

        public Rect Bounds => new Rect(From, To);
        /// 太小的画出来看不见，不算数。
        public bool IsVisible => Tool == AnnotationTool.Arrow ? (To - From).Length > 2 : Bounds.Width >= 2 && Bounds.Height >= 2;

        public Annotation Moved(Vector by) => new Annotation(Tool, From + by, To + by, Color, Width);

        /// 鼠标按在这个位置，算不算抓住了这处标注。tolerance：离线多近算"附近"。
        /// 方框只认边线，因为用户可能想在框里再画别的，或者拖动整张图；打码块只在正在标注时才抓，否则会妨碍拖动整张图。
        public bool IsGrabbed(Point p, double tolerance, bool includeMosaic)
        {
            double reach = tolerance + Width / 2;
            switch (Tool)
            {
                case AnnotationTool.Rectangle:
                    var outer = Rect.Inflate(Bounds, reach, reach);
                    if (!outer.Contains(p)) return false;
                    // 框太小、里面已经没有空的部分时，整块都算边线。
                    return Bounds.Width <= 2 * reach || Bounds.Height <= 2 * reach || !Rect.Inflate(Bounds, -reach, -reach).Contains(p);
                case AnnotationTool.Arrow: return Distance(p, From, To) <= reach;
                default: return includeMosaic && Bounds.Contains(p);
            }
        }

        /// 一个点到一条线段的最短距离。
        private static double Distance(Point p, Point a, Point b)
        {
            var line = b - a;
            double t = line.LengthSquared > 0 ? Math.Max(0, Math.Min(1, (p - a) * line / line.LengthSquared)) : 0;
            return (p - (a + t * line)).Length;
        }
    }

    /// 标注可选的颜色和粗细，以及现在选的是哪个。选过会记住，箭头和方框共用。
    public static class AnnotationStyles
    {
        public static readonly KeyValuePair<string, Color>[] Palette =
        {
            Named("红", 255, 59, 48), Named("橙", 255, 148, 0), Named("黄", 255, 204, 0), Named("绿", 51, 199, 89),
            Named("蓝", 0, 122, 255), Named("紫", 176, 82, 222), Named("黑", 0, 0, 0), Named("白", 255, 255, 255),
        };
        /// 粗细以 100% 缩放时的像素为准。
        public static readonly KeyValuePair<string, double>[] Widths =
        {
            new KeyValuePair<string, double>("细", 2), new KeyValuePair<string, double>("中", 4), new KeyValuePair<string, double>("粗", 7),
        };

        private static KeyValuePair<string, Color> Named(string name, byte r, byte g, byte b) => new KeyValuePair<string, Color>(name, Color.FromRgb(r, g, b));

        public static int ColorIndex { get; private set; }
        public static int WidthIndex { get; private set; } = 1;
        /// 用户改了选择。
        public static event Action Changed;

        public static void Set(int color, int width)
        {
            ColorIndex = color >= 0 && color < Palette.Length ? color : 0;
            WidthIndex = width >= 0 && width < Widths.Length ? width : 1;
            Changed?.Invoke();
        }

        public static IEnumerable<System.Windows.Controls.MenuItem> ColorItems()
        {
            for (int i = 0; i < Palette.Length; i++)
            {
                int index = i;
                var dot = new System.Windows.Shapes.Ellipse { Width = 12, Height = 12, Fill = new SolidColorBrush(Palette[i].Value), StrokeThickness = 1, VerticalAlignment = VerticalAlignment.Center };
                dot.SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty, "Dim");
                var item = Ui.Item(Palette[i].Key, () => Set(index, WidthIndex), i == ColorIndex);
                item.Header = Ui.Row(8, dot, Ui.Text(Palette[i].Key));
                yield return item;
            }
        }

        public static IEnumerable<System.Windows.Controls.MenuItem> WidthItems()
        {
            for (int i = 0; i < Widths.Length; i++)
            {
                int index = i;
                yield return Ui.Item(Widths[i].Key, () => Set(ColorIndex, index), i == WidthIndex);
            }
        }
    }

    /// 一张图当前的标注状态。按钮条和图片窗口共用它：按钮条据此显示正在用的工具。
    public sealed class AnnotationState
    {
        private AnnotationTool? tool;
        private int count;
        public event Action Changed;

        /// 正在用的工具；空表示没在标注，这时拖动图片是移动它。
        public AnnotationTool? Tool { get => tool; set { if (tool == value) return; tool = value; Changed?.Invoke(); } }
        /// 已经画了几处标注。
        public int Count { get => count; set { if (count == value) return; count = value; Changed?.Invoke(); } }

        /// 再点一次正在用的工具就是结束。
        public void Toggle(AnnotationTool t) => Tool = tool == t ? (AnnotationTool?)null : t;
    }

    /// 画标注，以及把标注合成到图片里。一张图一个。
    public sealed class AnnotationRenderer
    {
        private readonly Shot shot;
        private readonly int block;
        private BitmapSource blocks;

        public AnnotationRenderer(Shot shot)
        {
            this.shot = shot;
            block = Math.Max(2, (int)Math.Round(10 * shot.Scale));
        }

        /// 画布的坐标要已经换成图片像素。
        public void Draw(DrawingContext dc, IEnumerable<Annotation> annotations)
        {
            foreach (var a in annotations)
            {
                if (!a.IsVisible) continue;
                if (a.Tool == AnnotationTool.Mosaic) { DrawMosaic(dc, a.Bounds); continue; }
                var brush = new SolidColorBrush(a.Color);
                if (a.Tool == AnnotationTool.Rectangle)
                    dc.DrawRectangle(null, new Pen(brush, a.Width) { LineJoin = PenLineJoin.Round }, a.Bounds);
                else DrawArrow(dc, a, brush);
            }
        }

        private void DrawArrow(DrawingContext dc, Annotation a, Brush brush)
        {
            var line = a.To - a.From;
            // 线越粗，箭头的三角形也跟着变大，比例才协调。
            double head = Math.Min(Math.Max(12 * shot.Scale, a.Width * 4.5), line.Length * 0.6);
            line.Normalize();
            // 线只画到三角形的底边，免得线头从箭头尖上冒出来。
            dc.DrawLine(new Pen(brush, a.Width) { StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round }, a.From, a.To - line * head * 0.8);
            var geometry = new StreamGeometry();
            using (var g = geometry.Open())
            {
                g.BeginFigure(a.To, true, true);
                foreach (var angle in new[] { -180.0 / 7, 180.0 / 7 })
                {
                    var turn = Matrix.Identity;
                    turn.Rotate(angle);
                    g.LineTo(a.To - line * turn * head, false, false);
                }
            }
            dc.DrawGeometry(brush, null, geometry);
        }

        /// 色块按整张图统一划格子，算一次就够，拖动时只是换一块地方露出来。
        private void DrawMosaic(DrawingContext dc, Rect area)
        {
            if (blocks == null) blocks = Average();
            var group = new DrawingGroup();
            RenderOptions.SetBitmapScalingMode(group, BitmapScalingMode.NearestNeighbor);
            group.Children.Add(new ImageDrawing(blocks, new Rect(0, 0, blocks.PixelWidth * block, blocks.PixelHeight * block)));
            // 边线对齐到整个像素，否则边上那一列会半透明，露出一点原来的内容。
            area = new Rect(new Point(Math.Floor(area.Left), Math.Floor(area.Top)), new Point(Math.Ceiling(area.Right), Math.Ceiling(area.Bottom)));
            area.Intersect(new Rect(0, 0, shot.Image.PixelWidth, shot.Image.PixelHeight));
            if (area.IsEmpty) return;
            dc.PushClip(new RectangleGeometry(area));
            dc.DrawDrawing(group);
            dc.Pop();
        }

        /// 每一格取平均颜色，缩成一张小图。原来的细节在这一步就丢掉了。
        private BitmapSource Average()
        {
            int w = shot.Image.PixelWidth, h = shot.Image.PixelHeight, columns = (w + block - 1) / block, rows = (h + block - 1) / block;
            var pixels = Images.ToBgra(shot.Image);
            var small = new byte[columns * rows * 4];
            var sums = new int[columns * 3];
            for (int row = 0; row < rows; row++)
            {
                Array.Clear(sums, 0, sums.Length);
                int bottom = Math.Min(h, (row + 1) * block);
                for (int y = row * block; y < bottom; y++)
                    for (int x = 0, i = y * w * 4; x < w; x++, i += 4)
                    {
                        int s = x / block * 3;
                        sums[s] += pixels[i];
                        sums[s + 1] += pixels[i + 1];
                        sums[s + 2] += pixels[i + 2];
                    }
                for (int c = 0; c < columns; c++)
                {
                    int count = (bottom - row * block) * (Math.Min(w, (c + 1) * block) - c * block);
                    for (int k = 0; k < 3; k++) small[(row * columns + c) * 4 + k] = (byte)(sums[c * 3 + k] / count);
                }
            }
            var image = BitmapSource.Create(columns, rows, 96, 96, PixelFormats.Bgr32, null, small, columns * 4);
            image.Freeze();
            return image;
        }

        /// 把标注画进原图，得到一张新的图。打码的地方像素真的被改掉了，从导出的图里恢复不出原来的内容。
        public Shot Flatten(ICollection<Annotation> annotations)
        {
            if (annotations.Count == 0) return shot;
            int w = shot.Image.PixelWidth, h = shot.Image.PixelHeight;
            var visual = new DrawingVisual();
            RenderOptions.SetBitmapScalingMode(visual, BitmapScalingMode.NearestNeighbor);
            using (var dc = visual.RenderOpen())
            {
                dc.DrawImage(shot.Image, new Rect(0, 0, w, h));
                Draw(dc, annotations);
            }
            var target = new RenderTargetBitmap(w, h, 96, 96, PixelFormats.Pbgra32);
            target.Render(visual);
            var pixels = new byte[w * h * 4];
            target.CopyPixels(pixels, w * 4, 0);
            return new Shot(BitmapSource.Create(w, h, 96, 96, PixelFormats.Bgr32, null, pixels, w * 4), shot.Rect, shot.Scale);
        }
    }
}
