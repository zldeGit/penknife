using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Toolbox
{
    /// 截下来的一张图。
    public sealed class Shot
    {
        public readonly BitmapSource Image;
        /// 它在屏幕上的位置（真实像素）。
        public readonly RECT Rect;
        /// 截图时所在显示器的缩放比例，标注的线宽按它放大。
        public readonly double Scale;

        public Shot(BitmapSource image, RECT rect, double scale)
        {
            if (!image.IsFrozen) image.Freeze();
            Image = image;
            Rect = rect;
            Scale = scale;
        }

        /// 发给 AI 用的：长边不超过 1600 像素的 JPEG。
        public byte[] JpegForAI()
        {
            BitmapSource source = Image;
            double ratio = 1600.0 / Math.Max(Image.PixelWidth, Image.PixelHeight);
            if (ratio < 1) source = new TransformedBitmap(Image, new ScaleTransform(ratio, ratio));
            return Images.ToJpeg(source, 85);
        }

        /// PNG 和 JPEG 都压一遍，JPEG 明显更小（不到 PNG 的七成）才用它。
        public byte[] SmallestFile(out string extension)
        {
            var png = Images.ToPng(Image);
            var jpeg = Images.ToJpeg(Image, 90);
            bool useJpeg = jpeg.Length <= png.Length * 0.7;
            extension = useJpeg ? "jpg" : "png";
            return useJpeg ? jpeg : png;
        }
    }

    /// 按下快捷键那一刻一块显示器的画面。用完必须 Dispose，一块 4K 屏要占 33 MB。
    public sealed class FrozenScreen : IDisposable
    {
        public readonly Display Display;
        public RECT Bounds => Display.Bounds;
        public int Width => Bounds.Width;
        public int Height => Bounds.Height;
        /// 存着画面的绘图对象，和它的像素地址（每像素四字节：蓝、绿、红、空）。
        public readonly IntPtr Dc;
        public readonly IntPtr Bits;
        private readonly IntPtr bitmap, oldBitmap;
        private bool disposed;

        public FrozenScreen(Display display)
        {
            Display = display;
            Dc = Native.CreateCompatibleDC(IntPtr.Zero);
            bitmap = CreateBitmap(Dc, Width, Height, out Bits);
            oldBitmap = Native.SelectObject(Dc, bitmap);
        }

        public static IntPtr CreateBitmap(IntPtr dc, int width, int height, out IntPtr bits)
        {
            var header = new Native.BITMAPINFOHEADER { biSize = 40, biWidth = width, biHeight = -height, biPlanes = 1, biBitCount = 32 };
            var bitmap = Native.CreateDIBSection(dc, ref header, 0, out bits, IntPtr.Zero, 0);
            if (bitmap == IntPtr.Zero) throw new OutOfMemoryException("没有足够的内存存放屏幕画面");
            return bitmap;
        }

        /// 把每块显示器的当前画面各拷一份。失败时抛出异常，并保证不留下半截。
        public static List<FrozenScreen> CaptureAll()
        {
            var result = new List<FrozenScreen>();
            var screen = Native.GetDC(IntPtr.Zero);
            try
            {
                foreach (var display in Displays.All())
                {
                    var frozen = new FrozenScreen(display);
                    result.Add(frozen);
                    // 0x00CC0020 是原样复制；0x40000000 表示半透明的窗口也要拍进去。
                    if (!Native.BitBlt(frozen.Dc, 0, 0, frozen.Width, frozen.Height, screen, frozen.Bounds.Left, frozen.Bounds.Top, 0x40CC0020))
                        throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
                }
                Native.GdiFlush();
                return result;
            }
            catch
            {
                result.ForEach(r => r.Dispose());
                throw;
            }
            finally { Native.ReleaseDC(IntPtr.Zero, screen); }
        }

        /// 某一点的颜色，返回 0xRRGGBB。坐标是相对这块显示器左上角的像素，超出范围时取最近的边。
        public unsafe int Color(int x, int y)
        {
            x = Math.Max(0, Math.Min(x, Width - 1));
            y = Math.Max(0, Math.Min(y, Height - 1));
            return ((int*)Bits)[y * Width + x] & 0xFFFFFF;
        }

        /// 裁出一块。坐标相对这块显示器左上角。
        public Shot Crop(RECT rect)
        {
            rect = rect.Intersect(new RECT(0, 0, Width, Height));
            if (rect.IsEmpty) return null;
            var pixels = new byte[rect.Width * rect.Height * 4];
            for (int y = 0; y < rect.Height; y++)
                Marshal.Copy(Bits + ((rect.Top + y) * Width + rect.Left) * 4, pixels, y * rect.Width * 4, rect.Width * 4);
            var image = BitmapSource.Create(rect.Width, rect.Height, 96, 96, PixelFormats.Bgr32, null, pixels, rect.Width * 4);
            return new Shot(image, rect.Offset(Bounds.Left, Bounds.Top), Display.Scale);
        }

        public void Dispose()
        {
            if (disposed) return;
            disposed = true;
            Native.SelectObject(Dc, oldBitmap);
            Native.DeleteObject(bitmap);
            Native.DeleteDC(Dc);
        }
    }
}
