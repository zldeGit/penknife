using System;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Windows.Foundation;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage.Streams;

namespace Toolbox
{
    /// 把图片里的文字识别出来。用的是系统自带的文字识别，在本机完成，不联网，不需要 AI 接口。
    public static class TextRecognizer
    {
        public const string NoLanguage = "系统里没有装文字识别用的语言。请到 Windows 设置 › 时间和语言 › 语言和区域，给中文装上“光学字符识别”。";

        /// 返回识别出的文字，一行一段。图里没有字时返回空字符串；没有可用的识别语言时抛出异常。
        /// target：放大到相当于百分之几百缩放的屏幕。实测 100% 缩放下 12～16 号字，放大到 2 倍时认得最准，再大反而变差。
        public static Task<string> Recognize(Shot shot, double target = 2) => Task.Run(async () =>
        {
            var engine = Engine() ?? throw new InvalidOperationException(NoLanguage);
            var pixels = Prepare(shot.Image, target / shot.Scale, out int width, out int height);
            var writer = new DataWriter();
            writer.WriteBytes(pixels);
            using (var bitmap = SoftwareBitmap.CreateCopyFromBuffer(writer.DetachBuffer(), BitmapPixelFormat.Bgra8, width, height))
            {
                var result = await Finish(engine.RecognizeAsync(bitmap));
                return string.Join("\n", result.Lines.Select(l => Join(l.Words.Select(w => w.Text).ToArray())));
            }
        });

        /// 等系统的异步操作做完。现成的 await 写法要多引用一份十几兆的系统声明文件，这里自己接一下。
        private static Task<T> Finish<T>(IAsyncOperation<T> operation)
        {
            var done = new TaskCompletionSource<T>();
            operation.Completed = (o, status) =>
            {
                if (status == AsyncStatus.Completed) done.TrySetResult(o.GetResults());
                else done.TrySetException(o.ErrorCode ?? new OperationCanceledException());
            };
            return done.Task;
        }

        /// 中文的识别引擎也认英文，反过来不行，所以优先用中文的。
        private static OcrEngine Engine()
        {
            var chinese = OcrEngine.AvailableRecognizerLanguages.OrderByDescending(l => l.LanguageTag.StartsWith("zh-Hans")).FirstOrDefault(l => l.LanguageTag.StartsWith("zh"));
            return (chinese == null ? null : OcrEngine.TryCreateFromLanguage(chinese)) ?? OcrEngine.TryCreateFromUserProfileLanguages()
                ?? OcrEngine.AvailableRecognizerLanguages.Select(OcrEngine.TryCreateFromLanguage).FirstOrDefault(e => e != null);
        }

        private static byte[] Prepare(BitmapSource image, double factor, out int width, out int height)
        {
            double limit = (double)OcrEngine.MaxImageDimension / Math.Max(image.PixelWidth, image.PixelHeight);
            factor = Math.Min(Math.Max(factor, 1), limit);
            if (factor != 1) image = new TransformedBitmap(image, new ScaleTransform(factor, factor));
            width = image.PixelWidth;
            height = image.PixelHeight;
            var pixels = Images.ToBgra(image);
            for (int i = 3; i < pixels.Length; i += 4) pixels[i] = 255;
            return pixels;
        }

        /// 系统把每个汉字当成一个词。两边都不是中文时，中间才是真的空格。
        public static string Join(string[] words)
        {
            var text = new StringBuilder();
            foreach (var word in words.Where(w => w.Length > 0))
            {
                if (text.Length > 0 && !IsChinese(text[text.Length - 1]) && !IsChinese(word[0])) text.Append(' ');
                text.Append(word);
            }
            // “囗”是个几乎没人用的字，系统却常把“口”认成它。
            return text.Replace('囗', '口').ToString();
        }

        // 汉字，以及中文标点和全角字符。
        private static bool IsChinese(char c) => c >= 0x2E80 && c <= 0x9FFF || c >= 0xF900 && c <= 0xFAFF || c >= 0xFF00 && c <= 0xFFEF
            || c >= 0xD840 && c <= 0xDFFF || c == '—' || c == '…' || c >= 0x2018 && c <= 0x201D;
    }
}
