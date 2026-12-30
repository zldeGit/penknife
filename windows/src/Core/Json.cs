using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.Text;

namespace Toolbox
{
    /// JSON 的读和写。对象读成 Dictionary，数组读成 List，数字读成 double。
    /// 自己写一份，是为了不引入第三方库，也不加载系统里体积很大的那几个组件。
    public static class Json
    {
        // MARK: 读

        /// 内容不合法时抛出 FormatException。
        public static object Parse(string text)
        {
            var p = new Parser(text);
            var value = p.Value(0);
            p.SkipSpace();
            if (!p.AtEnd) throw p.Error();
            return value;
        }

        public static bool TryParse(string text, out object value)
        {
            try { value = Parse(text); return true; }
            catch (FormatException) { value = null; return false; }
        }

        private sealed class Parser
        {
            private readonly string s;
            private int i;
            public Parser(string text) { s = text ?? ""; }
            public bool AtEnd => i >= s.Length;
            public FormatException Error() => new FormatException("JSON 第 " + (i + 1) + " 个字符处格式不对");

            public void SkipSpace()
            {
                while (i < s.Length && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r' || s[i] == '\uFEFF')) i++;
            }

            public object Value(int depth)
            {
                if (depth > 512) throw Error();
                SkipSpace();
                if (AtEnd) throw Error();
                switch (s[i])
                {
                    case '{':
                        {
                            i++;
                            var d = new Dictionary<string, object>();
                            SkipSpace();
                            if (Take('}')) return d;
                            while (true)
                            {
                                SkipSpace();
                                if (AtEnd || s[i] != '"') throw Error();
                                var key = String();
                                SkipSpace();
                                if (!Take(':')) throw Error();
                                d[key] = Value(depth + 1);
                                SkipSpace();
                                if (Take(',')) continue;
                                if (Take('}')) return d;
                                throw Error();
                            }
                        }
                    case '[':
                        {
                            i++;
                            var a = new List<object>();
                            SkipSpace();
                            if (Take(']')) return a;
                            while (true)
                            {
                                a.Add(Value(depth + 1));
                                SkipSpace();
                                if (Take(',')) continue;
                                if (Take(']')) return a;
                                throw Error();
                            }
                        }
                    case '"': return String();
                    case 't': Word("true"); return true;
                    case 'f': Word("false"); return false;
                    case 'n': Word("null"); return null;
                    default: return Number();
                }
            }

            private bool Take(char c)
            {
                if (i < s.Length && s[i] == c) { i++; return true; }
                return false;
            }

            private void Word(string w)
            {
                if (string.CompareOrdinal(s, i, w, 0, w.Length) != 0) throw Error();
                i += w.Length;
            }

            private object Number()
            {
                int start = i;
                Take('-');
                if (Take('0')) { }
                else if (!Digits()) throw Error();
                if (Take('.') && !Digits()) throw Error();
                if (i < s.Length && (s[i] == 'e' || s[i] == 'E'))
                {
                    i++;
                    if (!Take('+')) Take('-');
                    if (!Digits()) throw Error();
                }
                return double.Parse(s.Substring(start, i - start), NumberStyles.Float, CultureInfo.InvariantCulture);
            }

            private bool Digits()
            {
                int start = i;
                while (i < s.Length && s[i] >= '0' && s[i] <= '9') i++;
                return i > start;
            }

            private string String()
            {
                i++;
                var b = new StringBuilder();
                while (true)
                {
                    if (AtEnd) throw Error();
                    char c = s[i++];
                    if (c == '"') return b.ToString();
                    if (c < ' ') throw Error();
                    if (c != '\\') { b.Append(c); continue; }
                    if (AtEnd) throw Error();
                    c = s[i++];
                    switch (c)
                    {
                        case '"': case '\\': case '/': b.Append(c); break;
                        case 'b': b.Append('\b'); break;
                        case 'f': b.Append('\f'); break;
                        case 'n': b.Append('\n'); break;
                        case 'r': b.Append('\r'); break;
                        case 't': b.Append('\t'); break;
                        case 'u':
                            if (i + 4 > s.Length || !ushort.TryParse(s.Substring(i, 4), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out var u)) throw Error();
                            b.Append((char)u);
                            i += 4;
                            break;
                        default: throw Error();
                    }
                }
            }
        }

        // MARK: 写

        public static string Write(object value, bool pretty = false)
        {
            var b = new StringBuilder();
            Write(b, value, pretty, 0);
            return b.ToString();
        }

        private static void Write(StringBuilder b, object value, bool pretty, int indent)
        {
            switch (value)
            {
                case null: b.Append("null"); break;
                case string s: WriteString(b, s); break;
                case bool v: b.Append(v ? "true" : "false"); break;
                case double d: b.Append(d.ToString("R", CultureInfo.InvariantCulture)); break;
                case IDictionary dict:
                    WriteList(b, dict.Keys, '{', '}', pretty, indent, key =>
                    {
                        WriteString(b, (string)key);
                        b.Append(pretty ? ": " : ":");
                        Write(b, dict[key], pretty, indent + 1);
                    });
                    break;
                case IEnumerable list:
                    WriteList(b, list, '[', ']', pretty, indent, item => Write(b, item, pretty, indent + 1));
                    break;
                case IFormattable f: b.Append(f.ToString(null, CultureInfo.InvariantCulture)); break;
                default: throw new ArgumentException("不能写成 JSON 的类型：" + value.GetType());
            }
        }

        private static void WriteList(StringBuilder b, IEnumerable items, char open, char close, bool pretty, int indent, Action<object> write)
        {
            b.Append(open);
            bool any = false;
            foreach (var item in items)
            {
                if (any) b.Append(',');
                any = true;
                if (pretty) b.Append('\n').Append(' ', (indent + 1) * 2);
                write(item);
            }
            if (any && pretty) b.Append('\n').Append(' ', indent * 2);
            b.Append(close);
        }

        private static void WriteString(StringBuilder b, string s)
        {
            b.Append('"');
            foreach (char c in s)
            {
                switch (c)
                {
                    case '"': b.Append("\\\""); break;
                    case '\\': b.Append("\\\\"); break;
                    case '\n': b.Append("\\n"); break;
                    case '\r': b.Append("\\r"); break;
                    case '\t': b.Append("\\t"); break;
                    default:
                        // 单独的半个代理字符转成 UTF-8 时会丢，也写成转义。
                        if (c < ' ' || char.IsSurrogate(c)) b.Append("\\u").Append(((int)c).ToString("x4"));
                        else b.Append(c);
                        break;
                }
            }
            b.Append('"');
        }

        // MARK: 取值的小工具：类型不对或没有这一项时返回默认值，旧设置文件缺字段也能读。

        public static Dictionary<string, object> Dict(this object o) => o as Dictionary<string, object> ?? new Dictionary<string, object>();
        public static object Get(this Dictionary<string, object> d, string key) => d.TryGetValue(key, out var v) ? v : null;
        public static string Str(this Dictionary<string, object> d, string key, string fallback = null) => d.Get(key) as string ?? fallback;
        public static bool Bool(this Dictionary<string, object> d, string key, bool fallback = false) => d.Get(key) is bool b ? b : fallback;
        public static double Num(this Dictionary<string, object> d, string key, double fallback = 0) => d.Get(key) is double n ? n : fallback;
        public static int Int(this Dictionary<string, object> d, string key, int fallback = 0) => d.Get(key) is double n ? (int)n : fallback;
        public static List<object> List(this Dictionary<string, object> d, string key) => d.Get(key) as List<object> ?? new List<object>();
    }
}
