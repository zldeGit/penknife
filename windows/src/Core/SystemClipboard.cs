using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Media.Imaging;

namespace Toolbox
{
    /// 读写系统剪贴板。
    ///
    /// 剪贴板每变一次，系统给的序号加一。Penknife 自己造成的变化记下序号，剪贴板历史见到就跳过。
    public static class SystemClipboard
    {
        public const uint UnicodeText = 13, Dib = 8, DibV5 = 17, Files = 15;
        public static readonly uint Png = Native.RegisterClipboardFormat("PNG");

        // 各家剪贴板工具和密码管理器之间通行的几个标记，带着它们的内容不该进历史。
        private static readonly uint Exclude = Native.RegisterClipboardFormat("ExcludeClipboardContentFromMonitorProcessing");
        private static readonly uint CanInclude = Native.RegisterClipboardFormat("CanIncludeInClipboardHistory");
        private static readonly uint ViewerIgnore = Native.RegisterClipboardFormat("Clipboard Viewer Ignore");

        // MARK: 哪些变化不记

        private static readonly Queue<uint> ignored = new Queue<uint>();

        private static void IgnoreCurrent()
        {
            lock (ignored)
            {
                ignored.Enqueue(Native.GetClipboardSequenceNumber());
                while (ignored.Count > 50) ignored.Dequeue();
            }
        }

        public static bool IsIgnored(uint sequence)
        {
            if (quiet > 0) return true;
            lock (ignored) return ignored.Contains(sequence);
        }

        private static volatile int quiet;

        /// Penknife 替用户按复制、粘贴的这一小段时间里，剪贴板的变化都不记。
        public static void BeginQuiet() => quiet++;

        /// 变化的通知会晚一点才到，所以多等一会儿再恢复记录。
        public static async void EndQuiet()
        {
            await System.Threading.Tasks.Task.Delay(200);
            quiet--;
        }

        /// 剪贴板现在的内容有没有声明"别记录我"。调用时剪贴板要已经打开。
        public static bool IsMarkedPrivate()
        {
            if (Native.IsClipboardFormatAvailable(Exclude) || Native.IsClipboardFormatAvailable(ViewerIgnore)) return true;
            if (!Native.IsClipboardFormatAvailable(CanInclude)) return false;
            var data = ReadBytes(CanInclude);
            return data != null && data.Length >= 4 && BitConverter.ToInt32(data, 0) == 0;
        }

        // MARK: 打开和读

        /// 别的程序可能正占着剪贴板，隔一小会儿再试，最多等 0.3 秒。
        public static bool Open(IntPtr owner)
        {
            for (int i = 0; i < 20; i++)
            {
                if (Native.OpenClipboard(owner)) return true;
                Thread.Sleep(15);
            }
            return false;
        }

        public static byte[] ReadBytes(uint format, long limit = long.MaxValue)
        {
            var h = Native.GetClipboardData(format);
            if (h == IntPtr.Zero) return null;
            long size = (long)Native.GlobalSize(h).ToUInt64();
            if (size == 0 || size > limit || size > int.MaxValue) return null;
            var p = Native.GlobalLock(h);
            if (p == IntPtr.Zero) return null;
            try
            {
                var data = new byte[size];
                Marshal.Copy(p, data, 0, data.Length);
                return data;
            }
            finally { Native.GlobalUnlock(h); }
        }

        public static string ReadText()
        {
            var data = ReadBytes(UnicodeText);
            if (data == null) return null;
            var text = Encoding.Unicode.GetString(data, 0, data.Length & ~1);
            int end = text.IndexOf('\0');
            return end >= 0 ? text.Substring(0, end) : text;
        }

        // MARK: 写

        private static bool Put(uint format, byte[] data)
        {
            var h = Native.GlobalAlloc(2, new UIntPtr((uint)Math.Max(data.Length, 1)));
            if (h == IntPtr.Zero) return false;
            Marshal.Copy(data, 0, Native.GlobalLock(h), data.Length);
            Native.GlobalUnlock(h);
            if (Native.SetClipboardData(format, h) != IntPtr.Zero) return true;
            Native.GlobalFree(h);
            return false;
        }

        /// owner 必须是 Penknife 自己的窗口，否则清空后写不进去。
        private static bool Write(Action put, bool ignore)
        {
            if (!Open(Shell.Window)) return false;
            try
            {
                Native.EmptyClipboard();
                put();
            }
            finally { Native.CloseClipboard(); }
            if (ignore) IgnoreCurrent();
            return true;
        }

        /// ignore：不让 Penknife 的剪贴板历史记它。isTemporary：同时告诉系统和别的剪贴板工具也别记。
        public static bool SetText(string text, bool ignore = false, bool isTemporary = false) => Write(() =>
        {
            Put(UnicodeText, Encoding.Unicode.GetBytes(text + "\0"));
            if (isTemporary) MarkPrivate();
        }, ignore || isTemporary);

        private static void MarkPrivate()
        {
            Put(Exclude, new byte[] { 1 });
            Put(CanInclude, new byte[4]);
        }

        /// 图片同时放两种格式：DIB 几乎所有软件都认，PNG 给少数只认它的软件。
        public static bool SetImage(BitmapSource image, byte[] png, bool ignore = false)
        {
            var dib = Images.ToDib(image);
            return Write(() =>
            {
                Put(Dib, dib);
                if (png != null) Put(Png, png);
            }, ignore);
        }

        // MARK: 保存和恢复

        /// 把剪贴板现在的内容记下来。只认能按字节复制的格式；总量超过 64 MB 就放弃，返回 null。
        public static List<KeyValuePair<uint, byte[]>> Snapshot()
        {
            var saved = new List<KeyValuePair<uint, byte[]>>();
            if (!Open(Shell.Window)) return null;
            try
            {
                long total = 0;
                var formats = new List<uint>();
                for (uint f = Native.EnumClipboardFormats(0); f != 0; f = Native.EnumClipboardFormats(f)) formats.Add(f);
                foreach (var f in formats)
                {
                    // 同一张图系统会自动换算出第二份 DIB，只存软件自己放的那份（先列出来的），否则一张 4K 截图就超限了。
                    if (f == Dib && saved.Exists(p => p.Key == DibV5) || f == DibV5 && saved.Exists(p => p.Key == Dib)) continue;
                    // 2、3、9、14 和 0x80～0x8E 是图形对象的句柄，不能按字节读；系统会从 DIB 自动换算出它们。
                    if (f == 2 || f == 3 || f == 9 || f == 14 || (f >= 0x80 && f <= 0x8E) || (f >= 0x0300 && f <= 0x03FF)) continue;
                    var data = ReadBytes(f);
                    if (data == null) continue;
                    total += data.Length;
                    if (total > 64_000_000) return null;
                    saved.Add(new KeyValuePair<uint, byte[]>(f, data));
                }
            }
            finally { Native.CloseClipboard(); }
            return saved;
        }

        public static void Restore(List<KeyValuePair<uint, byte[]>> saved)
        {
            if (saved == null) return;
            Write(() =>
            {
                foreach (var pair in saved) Put(pair.Key, pair.Value);
                if (saved.Count > 0) MarkPrivate();
            }, true);
        }
    }

    /// 图片格式之间的转换。
    public static class Images
    {
        public static byte[] ToPng(BitmapSource image) => Encode(new PngBitmapEncoder(), image);
        public static byte[] ToJpeg(BitmapSource image, int quality) => Encode(new JpegBitmapEncoder { QualityLevel = quality }, image);

        private static byte[] Encode(BitmapEncoder encoder, BitmapSource image)
        {
            encoder.Frames.Add(BitmapFrame.Create(image));
            using (var s = new MemoryStream())
            {
                encoder.Save(s);
                return s.ToArray();
            }
        }

        /// 每个像素四个字节，依次是蓝、绿、红、透明度。
        public static byte[] ToBgra(BitmapSource image)
        {
            if (image.Format != System.Windows.Media.PixelFormats.Bgr32 && image.Format != System.Windows.Media.PixelFormats.Bgra32)
                image = new FormatConvertedBitmap(image, System.Windows.Media.PixelFormats.Bgra32, null, 0);
            var data = new byte[image.PixelWidth * image.PixelHeight * 4];
            image.CopyPixels(data, image.PixelWidth * 4, 0);
            return data;
        }

        public static byte[] ToDib(BitmapSource image)
        {
            int w = image.PixelWidth, h = image.PixelHeight, stride = w * 4;
            var pixels = ToBgra(image);
            // DIB 里没有透明度。先把半透明的像素混到白底上，否则透明背景贴出来是黑的。
            if (image.Format != System.Windows.Media.PixelFormats.Bgr32)
                for (int i = 0; i < pixels.Length; i += 4)
                {
                    int a = pixels[i + 3];
                    if (a == 255) continue;
                    for (int c = i; c < i + 3; c++) pixels[c] = (byte)((pixels[c] * a + 255 * (255 - a) + 127) / 255);
                }
            var dib = new byte[40 + pixels.Length];
            BitConverter.GetBytes(40).CopyTo(dib, 0);
            BitConverter.GetBytes(w).CopyTo(dib, 4);
            BitConverter.GetBytes(h).CopyTo(dib, 8);
            BitConverter.GetBytes((short)1).CopyTo(dib, 12);
            BitConverter.GetBytes((short)32).CopyTo(dib, 14);
            BitConverter.GetBytes(pixels.Length).CopyTo(dib, 20);
            // DIB 的行是从下往上存的。
            for (int y = 0; y < h; y++) Buffer.BlockCopy(pixels, (h - 1 - y) * stride, dib, 40 + y * stride, stride);
            // 有的软件把第四个字节当透明度，全部写成不透明。
            for (int i = 43; i < dib.Length; i += 4) dib[i] = 255;
            return dib;
        }

        public static BitmapSource FromDib(byte[] dib)
        {
            if (dib == null || dib.Length < 40) return null;
            int header = BitConverter.ToInt32(dib, 0), bits = BitConverter.ToInt16(dib, 14), compression = BitConverter.ToInt32(dib, 16);
            int colors = BitConverter.ToInt32(dib, 32);
            if (header < 40 || header > dib.Length) return null;
            int palette = bits <= 8 ? (colors > 0 ? colors : 1 << bits) * 4 : 0;
            int masks = compression == 3 && header == 40 ? 12 : 0;
            // 前面补一个文件头就是一份完整的 BMP 文件，交给系统解码。
            var file = new byte[14 + dib.Length];
            file[0] = (byte)'B'; file[1] = (byte)'M';
            BitConverter.GetBytes(file.Length).CopyTo(file, 2);
            BitConverter.GetBytes(14 + header + palette + masks).CopyTo(file, 10);
            dib.CopyTo(file, 14);
            return Decode(file);
        }

        /// 解不开时返回 null。
        public static BitmapSource Decode(byte[] data)
        {
            try
            {
                var frame = BitmapDecoder.Create(new MemoryStream(data), BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad).Frames[0];
                frame.Freeze();
                return frame;
            }
            catch (Exception e) when (e is NotSupportedException || e is FileFormatException || e is ArgumentException || e is COMException || e is IOException || e is OverflowException)
            {
                return null;
            }
        }
    }
}
