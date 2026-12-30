using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace Toolbox
{
    /// 一个可以对剪贴板条目做的转换：按钮上写什么，点了之后得到什么。
    public sealed class DevConversion
    {
        public readonly string Title, Result;
        public DevConversion(string title, string result) { Title = title; Result = result; }
    }

    /// 开发者小工具：认出一段文字是不是时间戳、JSON、Base64 之类，并给出转换结果。
    /// 全部是本机上的纯计算，不联网，不依赖界面；只在用户打开剪贴板列表时才会被调用。
    public static class DevTools
    {
        /// 超过这个长度的文字不做识别，免得打开列表时卡一下。
        public const int MaxLength = 200_000;

        // 有些老的输入框只认 \r\n，单独的 \n 贴进去会挤成一行。
        private const string NewLine = "\r\n";

        // 遇到不合法的内容要报错，而不是悄悄换成问号，否则碰巧能解开的乱码也会被当成文字。
        private static readonly Encoding strictUtf8 = new UTF8Encoding(false, true);

        /// 这段文字能做哪些转换。认不出来就返回空。
        public static List<DevConversion> Conversions(string raw)
        {
            var list = new List<DevConversion>();
            var text = raw.Trim();
            if (text.Length == 0 || text.Length > MaxLength) return list;

            void Add(string title, string value) { if (value != null) list.Add(new DevConversion(title, value)); }

            // 下面几种是"整段文字就是这个东西"，认出一种就不再往下猜。
            Add("解析 JWT", DecodeJwt(text));
            if (list.Count > 0) return list;
            Add("转成时间", TimestampToDate(text));
            if (list.Count > 0) return list;
            if (IsJson(text))
            {
                // 挤在一行的给"格式化"，已经分行的给"压成一行"。
                if (text.Contains("\n")) Add("压成一行", ReformatJson(text, false));
                else Add("格式化 JSON", ReformatJson(text, true));
                // 接口返回的 JSON 里，中文常常是 \u4e2d 这种写法。有的话再多给一个"还原"按钮，还原后的内容排好版方便看。
                Add("还原 \\u 转义", DecodeUnicodeEscapes(ReformatJson(text, true)));
                return list;
            }
            Add("Base64 解码", DecodeBase64(text));
            if (list.Count > 0) return list;

            // 这两种是"文字里夹着编码"，可以同时出现。
            Add("网址解码", DecodeUrl(text));
            Add("还原 \\u 转义", DecodeUnicodeEscapes(text));
            return list;
        }

        // MARK: 时间戳

        /// 10 位是秒，13 位是毫秒。只认 2000 到 2100 年之间的，免得把普通数字也当成时间。
        public static string TimestampToDate(string text)
        {
            if ((text.Length != 10 && text.Length != 13) || !text.All(IsDigit)) return null;
            double value = double.Parse(text, CultureInfo.InvariantCulture);
            var date = LocalTime(text.Length == 13 ? value / 1000 : value);
            return date != null && date.Value.Year >= 2000 && date.Value.Year <= 2100 ? Format(date.Value) : null;
        }

        private static bool IsDigit(char c) => c >= '0' && c <= '9';

        private static DateTime? LocalTime(double seconds)
        {
            // 离谱的数字超出日期能表示的范围，不换算。这两头大约是公元 5 年和 8300 年。
            if (!(seconds > -62_000_000_000 && seconds < 200_000_000_000)) return null;
            return new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddTicks((long)(seconds * 1000) * TimeSpan.TicksPerMillisecond).ToLocalTime();
        }

        private static string Format(DateTime date) => date.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);

        // MARK: JSON

        /// 是不是一段完整的 JSON（最外层是对象或数组）。
        public static bool IsJson(string text) => text.Length > 0 && (text[0] == '{' || text[0] == '[') && Json.TryParse(text, out _);

        /// 重新排版一段 JSON。调用前要先用 IsJson 确认它合法。
        ///
        /// 没有"解析再输出"，因为那样会改动数字的写法（例如 1.0 变成 1）。
        /// 这里只是逐个字符走一遍，调整字符串之外的空白和换行，内容本身一个字都不动。
        public static string ReformatJson(string text, bool pretty)
        {
            var output = new StringBuilder(text.Length * 2);
            int indent = 0;
            // pendingOpen：刚写了一个 { 或 [，还不知道它是不是空的。等看到下一个符号再决定要不要换行缩进。
            bool inString = false, escaped = false, pendingOpen = false;

            void Line() => output.Append(NewLine).Append(' ', indent * 2);

            foreach (char c in text)
            {
                if (inString)
                {
                    output.Append(c);
                    if (escaped) escaped = false;
                    else if (c == '\\') escaped = true;
                    else if (c == '"') inString = false;
                    continue;
                }
                if (char.IsWhiteSpace(c)) continue;

                bool closing = c == '}' || c == ']';
                if (pendingOpen)
                {
                    pendingOpen = false;
                    // 空的 {} 或 []，保持紧凑，不换行。
                    if (closing) { output.Append(c); continue; }
                    if (pretty) { indent++; Line(); }
                }
                else if (closing && pretty)
                {
                    indent = Math.Max(indent - 1, 0);
                    Line();
                }

                output.Append(c);
                if (c == '"') inString = true;
                else if (c == '{' || c == '[') pendingOpen = true;
                else if (c == ',' && pretty) Line();
                else if (c == ':' && pretty) output.Append(' ');
            }
            return output.ToString();
        }

        // MARK: Base64

        /// Base64 是把任意内容编码成一串字母数字的办法。这里只认"解出来是可读文字"的情况。
        public static string DecodeBase64(string text)
        {
            if (text.Length < 8) return null;
            // 普通的英文单词、纯数字也只由这些字符组成，要排除掉，否则会被误认。
            if (text.All(IsDigit)) return null;
            if (text.All(c => (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')))
            {
                var rest = text.Substring(1);
                if (rest == rest.ToLowerInvariant() || text == text.ToUpperInvariant()) return null;
            }

            var decoded = Utf8(Base64Data(text));
            if (decoded == null || decoded.Length < 3) return null;
            // 解出来的东西要大部分是看得见的字符，否则多半只是碰巧能解开的乱码。
            int unreadable = decoded.Count(c => char.IsControl(c) && c != '\n' && c != '\r' && c != '\t');
            return (double)unreadable / decoded.Length < 0.05 ? decoded : null;
        }

        /// 把 Base64 文字还原成原始数据。兼容网址里用的变体（- 和 _）以及省略末尾等号的写法。
        private static byte[] Base64Data(string text)
        {
            var body = text.TrimEnd('=').Replace('-', '+').Replace('_', '/');
            // 系统的解码函数会放过中间的空白，这里先查一遍。
            if (body.Length % 4 == 1 || !body.All(c => IsDigit(c) || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '+' || c == '/')) return null;
            return Convert.FromBase64String(body.PadRight((body.Length + 3) / 4 * 4, '='));
        }

        private static string Utf8(byte[] data)
        {
            if (data == null) return null;
            try { return strictUtf8.GetString(data); }
            catch (DecoderFallbackException) { return null; }
        }

        // MARK: 网址编码

        /// 网址里的中文和符号会被写成 %E4%B8%AD 这样的形式，这里把它还原。有一处写法不对就整段不认。
        public static string DecodeUrl(string text)
        {
            if (text.IndexOf('%') < 0) return null;
            var source = Encoding.UTF8.GetBytes(text);
            var output = new List<byte>(source.Length);
            for (int i = 0; i < source.Length; i++)
            {
                if (source[i] != '%') { output.Add(source[i]); continue; }
                if (i + 2 >= source.Length || !Uri.IsHexDigit((char)source[i + 1]) || !Uri.IsHexDigit((char)source[i + 2])) return null;
                output.Add((byte)(Uri.FromHex((char)source[i + 1]) * 16 + Uri.FromHex((char)source[i + 2])));
                i += 2;
            }
            return Utf8(output.ToArray());
        }

        // MARK: \u 转义

        /// 接口返回的中文经常是 \u4e2d\u6587 这种形式，这里把它还原成能读的字。
        public static string DecodeUnicodeEscapes(string text)
        {
            var decoded = Regex.Replace(text, @"\\u([0-9A-Fa-f]{4})", m => ((char)Convert.ToInt32(m.Groups[1].Value, 16)).ToString());
            return decoded == text ? null : decoded;
        }

        // MARK: JWT

        /// JWT 是登录凭证的一种常见格式：三段用点连起来的 Base64，前两段解开是 JSON。
        /// 这里把头部和内容解出来排好版；第三段是签名，不是文字，不处理。
        public static string DecodeJwt(string text)
        {
            var parts = text.Split('.');
            if (parts.Length != 3 || parts.Any(p => p.Length == 0)) return null;
            string header = Utf8(Base64Data(parts[0])), payload = Utf8(Base64Data(parts[1]));
            if (header == null || payload == null || !IsJson(header) || !header.Contains("\"alg\"") || !IsJson(payload)) return null;

            var result = "头部：" + NewLine + ReformatJson(header, true) + NewLine + NewLine + "内容：" + NewLine + ReformatJson(payload, true);

            // 内容里的签发时间、过期时间是时间戳，顺手换成能读的时间。
            var values = Json.Parse(payload).Dict();
            var lines = new List<string>();
            foreach (var label in new[] { new[] { "iat", "签发时间" }, new[] { "nbf", "生效时间" }, new[] { "exp", "过期时间" } })
                if (values.Get(label[0]) is double seconds && LocalTime(seconds) is DateTime date) lines.Add(label[1] + "：" + Format(date));
            return lines.Count == 0 ? result : result + NewLine + NewLine + string.Join(NewLine, lines);
        }
    }
}
