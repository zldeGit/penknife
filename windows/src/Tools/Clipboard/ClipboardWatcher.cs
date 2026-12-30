using System;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Toolbox
{
    /// 从剪贴板里读出来、还没处理的内容。三个里面最多有一个有值。
    public sealed class ClipboardCapture
    {
        public string Text;
        public byte[] Png, Dib;
    }

    /// 监视剪贴板。系统在内容变化时发通知，平时不占资源。
    ///
    /// 单独占一条线程：有的软件（尤其远程桌面）等到别人来读时才去取数据，会让读的一方等上好几秒，不能卡住界面。
    public sealed class ClipboardWatcher : IDisposable
    {
        [DllImport("user32")] private static extern UIntPtr SetTimer(IntPtr h, UIntPtr id, uint ms, IntPtr callback);
        [DllImport("user32")] private static extern bool KillTimer(IntPtr h, UIntPtr id);
        private const uint WM_TIMER = 0x0113;
        private static readonly UIntPtr timer = new UIntPtr(1);

        /// 没压缩的图比存成 PNG 后大得多，这里只挡住离谱的；4 千万字节的上限在转成 PNG 之后再查。
        private const long MaxDibBytes = 250_000_000;

        private readonly MessageThread thread;
        private readonly Action<ClipboardCapture> onCapture;
        private RawWindow window;
        private int failures;

        /// onCapture 在监视线程上执行，要尽快返回。
        public ClipboardWatcher(Action<ClipboardCapture> onCapture)
        {
            this.onCapture = onCapture;
            thread = new MessageThread("剪贴板监视", () =>
            {
                window = RawWindow.MessageOnly(OnMessage);
                if (!Native.AddClipboardFormatListener(window.Handle)) Log.Info("监视剪贴板失败：" + Marshal.GetLastWin32Error());
            }, () =>
            {
                Native.RemoveClipboardFormatListener(window.Handle);
                window.Dispose();
            });
        }

        public void Dispose() => thread.Stop();

        private IntPtr? OnMessage(uint message, IntPtr w, IntPtr l)
        {
            if (message == Native.WM_CLIPBOARDUPDATE)
            {
                failures = 0;
                // 很多软件一次复制会分几步写，连着来几次通知。每来一次都重新计时，等它写完只读一次。
                SetTimer(window.Handle, timer, 60, IntPtr.Zero);
                return IntPtr.Zero;
            }
            if (message != WM_TIMER) return null;
            KillTimer(window.Handle, timer);
            Read();
            return IntPtr.Zero;
        }

        private void Read()
        {
            if (SystemClipboard.IsIgnored(Native.GetClipboardSequenceNumber())) return;
            if (!SystemClipboard.Open(window.Handle))
            {
                // 别的程序一直占着，过一会儿再来，三次都不行就算了。
                if (++failures < 3) SetTimer(window.Handle, timer, 500, IntPtr.Zero);
                return;
            }
            ClipboardCapture capture;
            try { capture = Capture(); }
            finally { Native.CloseClipboard(); }
            if (capture != null) onCapture(capture);
        }

        /// 调用时剪贴板已经打开。只把内容取出来，费时间的解码留到关上之后，免得别的软件用不了剪贴板。
        private static ClipboardCapture Capture()
        {
            // 复制文件时剪贴板里放的是文件的位置，记下来没有用处。
            if (SystemClipboard.IsMarkedPrivate() || Native.IsClipboardFormatAvailable(SystemClipboard.Files)) return null;

            bool hasImage = new[] { SystemClipboard.Png, SystemClipboard.Dib, SystemClipboard.DibV5 }.Any(Native.IsClipboardFormatAvailable);
            var text = Native.IsClipboardFormatAvailable(SystemClipboard.UnicodeText) ? SystemClipboard.ReadText() : null;
            if (IsTextWanted(text, hasImage)) return text.Length <= ClipboardStore.MaxTextLength ? new ClipboardCapture { Text = text } : null;
            if (!hasImage) return null;

            var png = SystemClipboard.ReadBytes(SystemClipboard.Png, ClipboardStore.MaxImageBytes);
            if (png != null) return new ClipboardCapture { Png = png };
            // 两种 DIB 里先列出来的是软件自己放的，另一种是系统换算的，用自己放的那份。
            for (uint f = Native.EnumClipboardFormats(0); f != 0; f = Native.EnumClipboardFormats(f))
                if (f == SystemClipboard.Dib || f == SystemClipboard.DibV5)
                {
                    var dib = SystemClipboard.ReadBytes(f, MaxDibBytes);
                    return dib == null ? null : new ClipboardCapture { Dib = dib };
                }
            return null;
        }

        /// 文字和图片同时存在时要判断用户复制的到底是哪个：
        /// - 表格、文档类软件复制文字时，会顺带附一张"长什么样"的图。这时要的是文字。
        /// - 浏览器里复制图片时，可能顺带附上图片的网址。这时要的是图。
        /// 所以：附带的文字只是一个网址，就按图片记；其他情况按文字记。
        public static bool IsTextWanted(string text, bool hasImage) => !string.IsNullOrWhiteSpace(text) && !(hasImage && IsBareUrl(text));

        /// 整段文字是不是只有一个网址（没有空格和换行）。
        private static bool IsBareUrl(string text)
        {
            var t = text.Trim();
            return !t.Any(char.IsWhiteSpace) && new[] { "http://", "https://", "file://", "data:" }.Any(p => t.StartsWith(p, StringComparison.Ordinal));
        }

        // MARK: 图片

        /// 把读到的图片整理成 PNG 并写进文件夹。解不开、太大时返回 null。费时间，放在后台线程上。
        public static ClipboardItem SaveImage(ClipboardCapture capture)
        {
            var image = capture.Png != null ? Images.Decode(capture.Png) : Opaque(Images.FromDib(capture.Dib));
            if (image == null) return null;
            var png = capture.Png ?? Images.ToPng(image);
            return png.Length <= ClipboardStore.MaxImageBytes ? ClipboardStore.SaveImage(png, image.PixelWidth, image.PixelHeight) : null;
        }

        /// 有的软件不填透明度，四个字节里的最后一个全是 0。照字面理解整张图都看不见，这时按不透明算。
        private static BitmapSource Opaque(BitmapSource image)
        {
            if (image == null || image.Format != PixelFormats.Bgra32) return image;
            var pixels = Images.ToBgra(image);
            for (int i = 3; i < pixels.Length; i += 4) if (pixels[i] != 0) return image;
            return BitmapSource.Create(image.PixelWidth, image.PixelHeight, 96, 96, PixelFormats.Bgr32, null, pixels, image.PixelWidth * 4);
        }
    }
}
