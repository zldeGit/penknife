using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace Toolbox
{
    /// AI 的一次回答。
    public sealed class AIResponse
    {
        public string Text;
        /// 回答之外要顺带告诉用户的一句话；没有就是 null。
        public string Note;
    }

    /// 一次要发给 AI 的内容。
    public sealed class AIRequest
    {
        public string Prompt;
        /// 要处理的文字；没有就不带。
        public string Text;
        /// 要处理的图片；没有就不带。
        public byte[] Image;
        public string ImageType = "image/png";
    }

    public sealed class AIException : Exception
    {
        /// 接口返回的状态码；不是接口报的错时为 0。
        public readonly int Status;
        public readonly string Body;
        public AIException(string message, int status = 0, string body = "") : base(message) { Status = status; Body = body; }
        public const string NotConfigured = "还没有配置 AI 接口。请打开 Penknife 的“AI 助手”页，填写接口地址、模型和密钥。";
    }

    /// 按 OpenAI 的"聊天补全"接口格式调用 AI：向 `接口地址/chat/completions` 发一个请求，等它一次性返回完整回答。
    public static class AIClient
    {
        /// 已经知道"不接受某一档思考等级"的服务和模型，后面的请求不再白白多试一次。只记在内存里。
        private static readonly HashSet<string> rejectedEfforts = new HashSet<string>();
        private static readonly Lazy<HttpClient> http = new Lazy<HttpClient>(() =>
        {
            // 默认同一个地址最多两个连接，第三个小窗口会一直排队；开着代理时所有地址还共用这两个。
            ServicePointManager.DefaultConnectionLimit = Math.Max(ServicePointManager.DefaultConnectionLimit, 16);
            // 不自动跟着跳转走：跳转后请求会被改成不带内容的，报出来的错和真正原因对不上。
            return new HttpClient(new HttpClientHandler { Proxy = new NearbyBypass(), AllowAutoRedirect = false }) { Timeout = TimeSpan.FromSeconds(90) };
        });

        /// 走系统里设置的代理，但本机和内网地址直接连：那里跑的模型，代理软件多半转发不过去。
        private sealed class NearbyBypass : IWebProxy
        {
            public ICredentials Credentials { get => WebRequest.DefaultWebProxy?.Credentials; set { } }
            public Uri GetProxy(Uri url) => IsBypassed(url) ? url : WebRequest.DefaultWebProxy.GetProxy(url);
            public bool IsBypassed(Uri url) => IsNearby(url) || WebRequest.DefaultWebProxy?.IsBypassed(url) != false;
        }

        /// 是不是本机或内网地址。只看地址本身，不去解析域名。
        public static bool IsNearby(Uri url)
        {
            if (url.IsLoopback) return true;
            if (!IPAddress.TryParse(url.DnsSafeHost, out var ip))
                return !url.Host.Contains(".") || url.Host.EndsWith(".local", StringComparison.OrdinalIgnoreCase) || url.Host.EndsWith(".lan", StringComparison.OrdinalIgnoreCase);
            var b = ip.GetAddressBytes();
            if (ip.AddressFamily == AddressFamily.InterNetworkV6) return ip.IsIPv6LinkLocal || (b[0] & 0xFE) == 0xFC;
            return b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] < 32) || (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254) || (b[0] == 100 && b[1] >= 64 && b[1] < 128);
        }

        /// 思考等级哪几档能用取决于模型，不接受时服务会返回 400。这时去掉这个参数自动再试一次，并在结果里说明。
        public static async Task<AIResponse> Complete(AIRequest request, string baseUrl, string model, string apiKey, string effort, CancellationToken cancel)
        {
            var key = $"{baseUrl}|{model}|{effort}";
            bool rejected;
            lock (rejectedEfforts) rejected = rejectedEfforts.Contains(key);
            if (string.IsNullOrEmpty(effort) || rejected)
                return new AIResponse { Text = await Send(request, baseUrl, model, apiKey, null, cancel) };
            try
            {
                return new AIResponse { Text = await Send(request, baseUrl, model, apiKey, effort, cancel) };
            }
            catch (AIException e) when (e.Status == 400)
            {
                var text = await Send(request, baseUrl, model, apiKey, null, cancel);
                // 不带这个参数就成功了，说明问题确实出在思考等级上。
                lock (rejectedEfforts) rejectedEfforts.Add(key);
                return new AIResponse
                {
                    Text = text,
                    Note = "这个模型不接受现在选的思考等级，这次没有带这个设置。可以到“AI 助手”页换一档，或选“不指定”。服务的原话：" + Shorten(e.Body, 160),
                };
            }
        }

        /// 图片转成文本、拼请求都要花时间，整段放到后台做，不卡界面。
        private static Task<string> Send(AIRequest request, string baseUrl, string model, string apiKey, string effort, CancellationToken cancel) => Task.Run(async () =>
        {
            var url = Endpoint(baseUrl) ?? throw new AIException("接口地址不对：" + baseUrl);
            // 请求头里放不了这些字符，不拦的话报出来的错和密钥看不出关系。
            if (apiKey.Any(c => c <= ' ' || c > '~')) throw new AIException("密钥里混进了空格、换行或中文，请重新粘贴一次。");
            using (var message = new HttpRequestMessage(HttpMethod.Post, url))
            {
                message.Headers.TryAddWithoutValidation("Authorization", "Bearer " + apiKey);
                // 默认会先问一声"能不能发"再发内容，有的服务和代理不认这一步。
                message.Headers.ExpectContinue = false;
                // 两次使用往往隔很久，留着的旧连接多半已被对方断开，再用就会报错。每次都用新的。
                message.Headers.ConnectionClose = true;
                message.Content = new StringContent(Body(request, model, effort), Encoding.UTF8, "application/json");
                try
                {
                    using (var response = await http.Value.SendAsync(message, cancel).ConfigureAwait(false))
                    {
                        var data = await response.Content.ReadAsByteArrayAsync().ConfigureAwait(false);
                        var body = Decode(data, response.Content.Headers.ContentType?.CharSet);
                        int status = (int)response.StatusCode;
                        if (status >= 300 && status < 400 && response.Headers.Location != null)
                            throw new AIException($"这个接口地址已经改到别处了，请把接口地址换成新的：{new Uri(url, response.Headers.Location)}", status, body);
                        if (status < 200 || status >= 300)
                            throw new AIException($"接口返回了错误（状态码 {status}{Hint(status)}）：{(body.Trim().Length == 0 ? "没有附带说明" : Shorten(body, 600))}", status, body);
                        var answer = Answer(body) ?? throw new AIException("接口返回的内容看不懂：" + (body.Trim().Length == 0 ? "是空的" : Shorten(body, 600)));
                        return answer.Length > 0 ? answer : throw new AIException("AI 这次没有回答任何内容。可以再试一次，或到“AI 助手”页换一档思考等级。");
                    }
                }
                // 取消时系统有时报的是"连接断了"，统一成取消。
                catch (Exception) when (cancel.IsCancellationRequested) { throw new OperationCanceledException(cancel); }
                catch (HttpRequestException e) { throw new AIException(Explain(e, url)); }
                catch (OperationCanceledException) { throw new AIException("等了 90 秒没有等到回答，请稍后再试。"); }
            }
        });

        /// 接口按规定都用 UTF-8，但出错页面可能来自代理或网关，不一定守规矩：依次试 UTF-8、它自己声明的编码、系统默认编码。
        public static string Decode(byte[] data, string charset)
        {
            try { return new UTF8Encoding(false, true).GetString(data).TrimStart('\uFEFF'); }
            catch (ArgumentException) { }
            var encoding = Encoding.Default;
            try { if (!string.IsNullOrEmpty(charset)) encoding = Encoding.GetEncoding(charset.Trim('"')); }
            catch (ArgumentException) { }
            using (var reader = new StreamReader(new MemoryStream(data), encoding, true)) return reader.ReadToEnd();
        }

        private static string Hint(int status)
        {
            switch (status)
            {
                case 401: return "，密钥不对或已失效";
                case 403: return "，没有权限";
                case 404: return "，接口地址或模型名不对";
                case 407: return "，代理软件要求登录";
                case 413: return "，发送的内容太大";
                case 429: return "，请求太频繁或额度用完了";
                default: return status >= 500 ? "，服务那边出了问题" : "";
            }
        }

        /// 把连接失败说成人话，再附上系统的原话和用的代理，方便查是哪一段不通。
        private static string Explain(Exception e, Uri url)
        {
            var status = WebExceptionStatus.UnknownError;
            for (; e.InnerException != null; e = e.InnerException) if (e is WebException w) status = w.Status;
            if (e is WebException last) status = last.Status;
            string reason;
            switch (status)
            {
                case WebExceptionStatus.NameResolutionFailure: reason = "找不到这个地址，请检查有没有写错、网络通不通"; break;
                case WebExceptionStatus.ProxyNameResolutionFailure: reason = "找不到系统里设置的代理"; break;
                case WebExceptionStatus.ConnectFailure: reason = "对方没有响应"; break;
                case WebExceptionStatus.TrustFailure: reason = "对方的安全证书有问题"; break;
                case WebExceptionStatus.SecureChannelFailure:
                case WebExceptionStatus.SendFailure:
                    reason = url.Scheme == "https" ? "建立加密连接失败。如果这个接口不加密，地址要以 http:// 开头" : "发送途中断开了"; break;
                default: reason = "连接中途断开了，可以再试一次"; break;
            }
            var proxy = new NearbyBypass();
            var via = proxy.IsBypassed(url) ? "" : $"，经过系统代理 {proxy.GetProxy(url).Authority}";
            return $"连不上接口：{reason}。（{url.Authority}{via}。系统的原话：{e.Message}）";
        }

        /// 回答通常是一段字符串；个别服务会拆成几段，这里把其中的文字拼起来。看不懂时返回 null。
        public static string Answer(string body)
        {
            if (!Json.TryParse(body, out var parsed)) return null;
            var message = parsed.Dict().List("choices").FirstOrDefault().Dict().Get("message").Dict();
            var content = message.Get("content");
            if (content is string s) return s.Trim();
            if (content is List<object> parts) return string.Concat(parts.Select(p => p.Dict().Str("text", ""))).Trim();
            return null;
        }

        /// 只有文字时，内容是一段字符串；带图片时是"文字 + 图片"两段，图片转成文本编码内嵌在请求里。
        public static string Body(AIRequest request, string model, string effort)
        {
            var prompt = request.Prompt;
            if (!string.IsNullOrEmpty(request.Text)) prompt += "\n\n" + request.Text;
            object content = prompt;
            if (request.Image != null)
            {
                content = new List<object>
                {
                    new Dictionary<string, object> { ["type"] = "text", ["text"] = prompt },
                    new Dictionary<string, object>
                    {
                        ["type"] = "image_url",
                        ["image_url"] = new Dictionary<string, object> { ["url"] = $"data:{request.ImageType};base64,{Convert.ToBase64String(request.Image)}" },
                    },
                };
            }
            var body = new Dictionary<string, object>
            {
                ["model"] = model.Trim(),
                ["messages"] = new List<object> { new Dictionary<string, object> { ["role"] = "user", ["content"] = content } },
            };
            if (!string.IsNullOrEmpty(effort)) body["reasoning_effort"] = effort;
            return Json.Write(body);
        }

        /// 用户填的地址可能带或不带末尾的斜杠，也可能已经写到了 /chat/completions，这里统一补齐。
        public static Uri Endpoint(string baseUrl)
        {
            var address = (baseUrl ?? "").Trim().TrimEnd('/');
            if (address.Length == 0 || address.EndsWith(":")) return null;
            if (!address.Contains("://"))
            {
                // 没写开头时替用户补上。本机和内网的服务几乎都不加密，补 http，其余补 https。
                bool nearby = Uri.TryCreate("http://" + address, UriKind.Absolute, out var guess) && IsNearby(guess);
                address = (nearby ? "http://" : "https://") + address;
            }
            // 有的服务要求地址后面带 ?api-version= 这样的参数，要补在它前面。
            int mark = address.IndexOf('?');
            var query = mark < 0 ? "" : address.Substring(mark);
            if (mark >= 0) address = address.Substring(0, mark).TrimEnd('/');
            if (!address.EndsWith("/chat/completions", StringComparison.Ordinal)) address += "/chat/completions";
            return Uri.TryCreate(address + query, UriKind.Absolute, out var url) && url.Host.Length > 0 && (url.Scheme == "http" || url.Scheme == "https") ? url : null;
        }

        public static string Shorten(string text, int limit) => text.Length > limit ? text.Substring(0, limit) + "…" : text;
    }
}
