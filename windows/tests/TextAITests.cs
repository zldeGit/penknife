using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Toolbox.Tests
{
    /// 只监听本机的假接口。端口由系统分配。每个请求按顺序用下一个应答，最后一个重复用。
    internal sealed class FakeServer : IDisposable
    {
        public sealed class Reply
        {
            public int Status = 200;
            public byte[] Body = new byte[0];
            public string Type = "application/json", Extra = "";
            /// 不应答，一直挂着。
            public bool Hang;
            public static Reply Text(int status, string body) => new Reply { Status = status, Body = Encoding.UTF8.GetBytes(body) };
            public static Reply Answer(string text) => Text(200, Json.Write(new Dictionary<string, object> { ["choices"] = new List<object> { new Dictionary<string, object> { ["message"] = new Dictionary<string, object> { ["content"] = text } } } }));
        }

        public readonly List<string> Heads = new List<string>(), Bodies = new List<string>();
        public volatile bool Dropped;
        private readonly TcpListener listener = new TcpListener(IPAddress.Loopback, 0);
        private readonly Reply[] replies;
        public int Port => ((IPEndPoint)listener.LocalEndpoint).Port;
        public string Url => $"http://127.0.0.1:{Port}/v1";

        public FakeServer(params Reply[] replies)
        {
            this.replies = replies;
            listener.Start();
            new Thread(Loop) { IsBackground = true }.Start();
        }

        private void Loop()
        {
            try
            {
                while (true)
                {
                    var client = listener.AcceptTcpClient();
                    new Thread(() => { try { Serve(client); } catch (IOException) { } catch (SocketException) { } }) { IsBackground = true }.Start();
                }
            }
            catch (SocketException) { }
            catch (InvalidOperationException) { }
        }

        private void Serve(TcpClient client)
        {
            using (client)
            {
                var stream = client.GetStream();
                var head = new List<byte>();
                while (head.Count < 4 || !(head[head.Count - 4] == 13 && head[head.Count - 3] == 10 && head[head.Count - 2] == 13 && head[head.Count - 1] == 10))
                {
                    int b = stream.ReadByte();
                    // 0x16 是加密连接的开头，真的不加密的服务会直接断开。
                    if (b < 0 || (head.Count == 0 && b == 0x16)) return;
                    head.Add((byte)b);
                }
                var text = Encoding.ASCII.GetString(head.ToArray());
                var lengthLine = text.Split('\n').FirstOrDefault(l => l.StartsWith("Content-Length:", StringComparison.OrdinalIgnoreCase));
                var body = new byte[lengthLine == null ? 0 : int.Parse(lengthLine.Substring(15).Trim())];
                for (int i = 0; i < body.Length;)
                {
                    int n = stream.Read(body, i, body.Length - i);
                    if (n <= 0) return;
                    i += n;
                }
                Reply reply;
                lock (Bodies)
                {
                    reply = replies[Math.Min(Bodies.Count, replies.Length - 1)];
                    Heads.Add(text);
                    Bodies.Add(Encoding.UTF8.GetString(body));
                }
                if (reply.Hang)
                {
                    try { stream.ReadByte(); } catch (IOException) { }
                    Dropped = true;
                    return;
                }
                var header = Encoding.ASCII.GetBytes($"HTTP/1.1 {reply.Status} X\r\nContent-Type: {reply.Type}\r\nContent-Length: {reply.Body.Length}\r\n{reply.Extra}Connection: close\r\n\r\n");
                stream.Write(header, 0, header.Length);
                stream.Write(reply.Body, 0, reply.Body.Length);
            }
        }

        public void Dispose() => listener.Stop();
    }

    public static class TextAIClientTests
    {
        private static AIResponse Ask(string url, string effort = "", AIRequest request = null, string key = "k-test", CancellationToken cancel = default) =>
            Check.Wait(AIClient.Complete(request ?? new AIRequest { Prompt = "要求", Text = "内容" }, url, " m1 ", key, effort, cancel), 20000);

        private static string Fails(Action action)
        {
            try { action(); }
            catch (AIException e) { return e.Message; }
            throw new Exception("本该报错");
        }

        private static void Has(string text, params string[] parts)
        {
            foreach (var p in parts) Check.That(text.Contains(p), $"“{text}”里应有“{p}”");
        }

        public static void 正常回答和请求结构()
        {
            using (var server = new FakeServer(FakeServer.Reply.Answer("  你好\n🙂 ")))
            {
                Check.Equal("你好\n🙂", Ask(server.Url + "/", "low").Text);
                Has(server.Heads[0], "POST /v1/chat/completions HTTP/1.1", "Authorization: Bearer k-test", "application/json");
                Check.That(!server.Heads[0].Contains("100-continue"), "不先问再发");
                var body = Json.Parse(server.Bodies[0]).Dict();
                Check.Equal("m1", body.Str("model"));
                Check.Equal("low", body.Str("reasoning_effort"));
                Check.Equal("要求\n\n内容", body.List("messages")[0].Dict().Str("content"));
            }
        }

        public static void 带大图片的请求()
        {
            var image = new byte[9_000_000];
            new Random(1).NextBytes(image);
            using (var server = new FakeServer(FakeServer.Reply.Answer("图")))
            {
                Ask(server.Url, request: new AIRequest { Prompt = "看图", Image = image, ImageType = "image/jpeg" });
                var body = Json.Parse(server.Bodies[0]).Dict();
                Check.That(!body.ContainsKey("reasoning_effort"), "没指定思考等级就不带");
                var parts = body.List("messages")[0].Dict().List("content");
                Check.Equal("看图", parts[0].Dict().Str("text"));
                var url = parts[1].Dict().Get("image_url").Dict().Str("url");
                Has(url.Substring(0, 30), "data:image/jpeg;base64,");
                Check.That(Convert.FromBase64String(url.Substring(23)).SequenceEqual(image), "图片原样送到");
            }
        }

        public static void 思考等级被拒后重试一次并记住()
        {
            using (var server = new FakeServer(FakeServer.Reply.Text(400, "{\"error\":\"bad effort\"}"), FakeServer.Reply.Answer("好")))
            {
                var first = Ask(server.Url, "none");
                Check.Equal("好", first.Text);
                Has(first.Note, "不接受", "bad effort");
                Check.That(server.Bodies[0].Contains("reasoning_effort") && !server.Bodies[1].Contains("reasoning_effort"), "第二次不带");
                Check.Equal(null, Ask(server.Url, "none").Note);
                Check.Equal(3, server.Bodies.Count, "第二次使用只发一个请求");
                Ask(server.Url, "high");
                Has(server.Bodies[3], "\"reasoning_effort\":\"high\"");
            }
        }

        public static void 出错时说得清楚()
        {
            using (var server = new FakeServer(
                FakeServer.Reply.Text(401, "{\"error\":\"invalid key\"}"), FakeServer.Reply.Text(500, ""),
                FakeServer.Reply.Text(200, "<html>登录</html>"), FakeServer.Reply.Answer(""),
                new FakeServer.Reply { Status = 301, Extra = "Location: https://new.example.com/v1/chat/completions\r\n" },
                new FakeServer.Reply { Status = 502, Type = "text/html; charset=gbk", Body = Encoding.GetEncoding(936).GetBytes("网关出错") }))
            {
                Has(Fails(() => Ask(server.Url)), "401", "密钥不对", "invalid key");
                Has(Fails(() => Ask(server.Url)), "500", "服务那边出了问题", "没有附带说明");
                Has(Fails(() => Ask(server.Url)), "看不懂", "<html>登录</html>");
                Has(Fails(() => Ask(server.Url)), "没有回答任何内容");
                Has(Fails(() => Ask(server.Url)), "https://new.example.com/v1/chat/completions");
                Has(Fails(() => Ask(server.Url)), "502", "网关出错");
                // 对不加密的端口发起加密连接
                var tls = Fails(() => Ask($"https://127.0.0.1:{server.Port}/v1"));
                Harness.Print("      " + tls);
                Has(tls, "加密连接失败");
            }
            Has(Fails(() => Ask("http://127.0.0.1:1/v1", key: "a b")), "密钥里混进了");
            Has(Fails(() => Ask("ftp://x")), "接口地址不对");
            var refused = Fails(() => Ask("http://127.0.0.1:1/v1"));
            Harness.Print("      " + refused);
            Has(refused, "没有响应");
        }

        public static void 取消时马上停下()
        {
            using (var server = new FakeServer(new FakeServer.Reply { Hang = true }))
            using (var cancel = new CancellationTokenSource())
            {
                var task = AIClient.Complete(new AIRequest { Prompt = "x" }, server.Url, "m", "k", "", cancel.Token);
                Check.That(Check.Pump(() => server.Bodies.Count == 1), "请求已发出");
                cancel.Cancel();
                Check.That(Check.Pump(() => task.IsCompleted), "马上结束");
                try { task.GetAwaiter().GetResult(); throw new Exception("本该取消"); }
                catch (OperationCanceledException) { }
                Check.That(Check.Pump(() => server.Dropped), "连接已断开");
            }
        }

        public static void 同时开很多个不排队()
        {
            using (var server = new FakeServer(new FakeServer.Reply { Hang = true }))
            using (var cancel = new CancellationTokenSource())
            {
                var tasks = Enumerable.Range(0, 5).Select(_ => AIClient.Complete(new AIRequest { Prompt = "x" }, server.Url, "m", "k", "", cancel.Token)).ToList();
                bool all = Check.Pump(() => server.Bodies.Count == 5);
                cancel.Cancel();
                Check.Pump(() => tasks.All(t => t.IsCompleted));
                foreach (var t in tasks) { var ignored = t.Exception; }
                Check.That(all, "五个请求都已发出");
            }
        }

        public static void 代理只用在外网地址上()
        {
            var old = WebRequest.DefaultWebProxy;
            using (var proxy = new FakeServer(FakeServer.Reply.Answer("经过代理")))
            using (var direct = new FakeServer(FakeServer.Reply.Answer("直连")))
                try
                {
                    WebRequest.DefaultWebProxy = new WebProxy($"http://127.0.0.1:{proxy.Port}");
                    Check.Equal("直连", Ask(direct.Url).Text);
                    Check.Equal("经过代理", Ask("http://api.example.com/v1").Text);
                    Has(proxy.Heads[0], "POST http://api.example.com/v1/chat/completions");
                    WebRequest.DefaultWebProxy = new WebProxy("http://127.0.0.1:1");
                    Has(Fails(() => Ask("http://api.example.com/v1")), "经过系统代理 127.0.0.1:1");
                }
                finally { WebRequest.DefaultWebProxy = old; }
            foreach (var near in new[] { "localhost", "127.0.0.1", "10.1.2.3", "172.31.0.1", "192.168.1.5:8000", "nas", "nas.local", "[::1]", "[fd00::1]", "100.64.0.1" })
                Check.That(AIClient.IsNearby(new Uri("http://" + near)), near);
            foreach (var far in new[] { "api.openai.com", "8.8.8.8", "172.32.0.1", "100.128.0.1", "[2001:db8::1]" })
                Check.That(!AIClient.IsNearby(new Uri("http://" + far)), far);
        }

        public static void 分段内容和编码()
        {
            string Wrap(string content) => "\uFEFF{\"choices\":[{\"message\":{\"content\":" + content + "}}]}";
            Check.Equal("前后", AIClient.Answer(Wrap("[{\"type\":\"text\",\"text\":\"前\"},{\"type\":\"image\"},{\"type\":\"text\",\"text\":\"后 \"}]")));
            foreach (var bad in new[] { "", "[]", "{}", "{\"choices\":[]}", "{\"choices\":[null]}", Wrap("null"), Wrap("5") }) Check.Equal(null, AIClient.Answer(bad), bad);
            var bom = new byte[] { 0xEF, 0xBB, 0xBF }.Concat(Encoding.UTF8.GetBytes("中")).ToArray();
            Check.Equal("中", AIClient.Decode(bom, "gbk"));
            Check.Equal("中文", AIClient.Decode(Encoding.GetEncoding(936).GetBytes("中文"), "\"GBK\""));
            AIClient.Decode(Encoding.GetEncoding(936).GetBytes("中文"), "不存在的编码");
        }

        public static void 地址补全()
        {
            void Same(string input, string expected) => Check.Equal(expected, AIClient.Endpoint(input)?.AbsoluteUri, input);
            const string full = "https://a.com/v1/chat/completions";
            foreach (var s in new[] { "https://a.com/v1", " https://a.com/v1// ", "a.com/v1", full, full + "/", "HTTPS://A.com/v1" }) Same(s, full);
            Same("http://a.com:8080", "http://a.com:8080/chat/completions");
            Same("localhost:11434/v1", "http://localhost:11434/v1/chat/completions");
            Same("192.168.1.9:8000/v1", "http://192.168.1.9:8000/v1/chat/completions");
            Same("https://a.com/x/?api-version=1", "https://a.com/x/chat/completions?api-version=1");
            foreach (var bad in new[] { null, "", "  ", "/", "https://", "ftp://a.com", "file:///c:/x", "有 空格" }) Same(bad, null);
        }
    }

    public static class TextAIToolTests
    {
        private static readonly AISettings settings = AISettings.Shared;

        /// 正式程序里，界面线程上的异步操作会回到界面线程继续；测试直接调用时要自己设好这一条。
        internal static void OnUiThread() => SynchronizationContext.SetSynchronizationContext(new System.Windows.Threading.DispatcherSynchronizationContext());

        private static TextAITool Fresh(bool configured = false)
        {
            OnUiThread();
            settings.Commands = AICommand.Presets();
            settings.BaseUrl = configured ? "http://127.0.0.1:1/v1" : "";
            settings.Model = configured ? "m" : "";
            settings.Effort = "none";
            settings.SetKey(configured ? "k-test" : "");
            Harness.LastToast = null;
            return new TextAITool();
        }

        private static List<string> SavedNames() =>
            SettingsFile.Load("ai.json").Dict().List("commands").Select(c => c.Dict().Str("name")).ToList();

        public static void 指令增删和恢复预置()
        {
            using (var tool = Fresh())
            {
                int changes = 0;
                tool.ListChanged += () => changes++;
                var translate = tool.Commands.First();
                tool.Delete(translate);
                tool.SetName(translate, "别的");
                Check.Equal("翻译", tool.Commands.First().Name);
                tool.SetName(settings.Commands[1], "改写");
                tool.Delete(settings.Commands[2]);
                tool.Add();
                Check.Equal("翻译,改写,总结,新指令", string.Join(",", SavedNames()));
                tool.RestorePresets();
                Check.Equal("翻译,改写,总结,新指令,解释", string.Join(",", SavedNames()), "改过名的不重复补");
                Check.Equal(3, changes);
            }
        }

        public static void 停手后才存盘且存取一致()
        {
            var combo = ShortcutBindings.Of(new[] { new KeyCombo(0x86, Mods.Ctrl | Mods.Alt | Mods.Shift, leftOnly: Mods.Alt) });
            using (var tool = Fresh())
            {
                settings.Save();
                tool.SetBaseUrl("https://a.com/v1");
                tool.SetPrompt(settings.Commands[1], "第一行\r\n第二行“引号”");
                Check.Equal("", SettingsFile.Load("ai.json").Dict().Str("baseURL"), "还没停手");
                Check.That(Check.Pump(() => SettingsFile.Load("ai.json").Dict().Str("baseURL") == "https://a.com/v1", 2000), "停手后存盘");
                tool.SetEffort("");
                settings.Commands[1].Combo = combo;
                tool.SetModel("m2");
            }
            // Dispose 时把没存的存了
            settings.BaseUrl = settings.Model = settings.Effort = "x";
            settings.Commands.Clear();
            settings.Reload();
            Check.Equal("https://a.com/v1|m2|", $"{settings.BaseUrl}|{settings.Model}|{settings.Effort}");
            Check.Equal("第一行\r\n第二行“引号”", settings.Commands[1].Prompt);
            Check.Equal(combo.Values[0], settings.Commands[1].Combo.Values[0]);
            SettingsFile.Save("ai.json", new Dictionary<string, object> { ["commands"] = new List<object>() });
            settings.Reload();
            Check.That(settings.Commands.Single().IsTranslate && settings.Effort == "none", "缺的内容补默认值");
        }

        public static void 触发流程()
        {
            Check.NeedsDesktop();
            using (var tool = Fresh())
            {
                var pending = new Queue<TaskCompletionSource<SelectedText.Selection>>();
                int reads = 0;
                var log = new List<string>();
                AIRequest sent = null;
                tool.ReadSelection = () => { reads++; pending.Enqueue(new TaskCompletionSource<SelectedText.Selection>()); return pending.Peek().Task; };
                tool.OpenPanel = (title, request, near, previous) => { log.Add("开" + title); sent = request; return () => log.Add("关" + title); };
                void Give(string text) => pending.Dequeue().SetResult(text == null ? null : new SelectedText.Selection { Text = text });
                string id = AICommand.TranslateId;

                tool.Trigger(id);
                Check.That(Harness.LastToast == AIException.NotConfigured && reads == 0, "没配置时不取文字");
                settings.BaseUrl = settings.Model = "m";
                settings.SetKey("k-test");
                tool.Add();
                tool.Trigger(settings.Commands.Last().Id);
                Check.That(Harness.LastToast.Contains("还没有写要求") && reads == 0, "没写要求");

                tool.Trigger(id);
                tool.Trigger(id);
                tool.Trigger(AICommand.PolishId);
                Check.Equal(1, reads, "取字时连按");
                Check.Pump(() => false, 10);
                Give(null);
                Check.That(Check.Pump(() => Harness.LastToast == "没有选中文字"), "没有选中");
                tool.Trigger(id);
                Give(new string('字', 30001));
                Check.That(Check.Pump(() => Harness.LastToast.Contains("30001")), "太长");
                Check.Equal(0, log.Count);
                foreach (var next in new[] { id, id, AICommand.PolishId })
                {
                    tool.Trigger(next);
                    Give("原文");
                    Check.Pump(() => false, 30);
                }
                Check.Equal("开翻译,关翻译,开翻译,开润色", string.Join(",", log));
                Check.Equal("原文", sent.Text);
            }
        }

        public static void 测试连接()
        {
            Check.NeedsDesktop();
            using (var server = new FakeServer(FakeServer.Reply.Answer("正常"), FakeServer.Reply.Text(401, "no")))
            using (var tool = Fresh())
            {
                tool.TestConnection();
                Check.That(tool.TestError.Contains("三样"), "没填齐");
                settings.BaseUrl = server.Url;
                settings.Model = "m";
                tool.SetKey("k-test");
                Check.Equal(null, tool.TestError, "改了设置就清掉结果");
                tool.TestConnection();
                Check.That(tool.IsTesting && Check.Pump(() => !tool.IsTesting) && tool.TestAnswer == "正常", "通了");
                tool.TestConnection();
                Check.That(Check.Pump(() => !tool.IsTesting) && tool.TestError.Contains("401"), "失败");
                tool.TestConnection();
                tool.SetModel("别的");
                Check.That(Check.Pump(() => !tool.IsTesting) && tool.TestError == null, "旧设置的结果不显示");
            }
        }

        // MARK: 界面

        private static IEnumerable<T> Find<T>(DependencyObject root) where T : DependencyObject
        {
            for (int i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
            {
                var child = VisualTreeHelper.GetChild(root, i);
                if (child is T t) yield return t;
                foreach (var deeper in Find<T>(child)) yield return deeper;
            }
        }

        public static void 设置页外观()
        {
            using (var tool = Fresh()) Check.Render(() => tool.CreatePage(), "AI设置页-未配置", 760, 1250);
            using (var server = new FakeServer(FakeServer.Reply.Text(400, "{\"error\":{\"message\":\"Unsupported value: 'none'\"}}"), FakeServer.Reply.Answer("正常"), FakeServer.Reply.Text(401, "{\"error\":{\"message\":\"Incorrect API key provided\"}}")))
            using (var tool = Fresh(true))
            {
                settings.BaseUrl = server.Url;
                settings.Commands[1].Combo = ShortcutBindings.Of(new[] { new KeyCombo('T', Mods.Ctrl | Mods.Alt) });
                settings.Commands[1].Prompt = string.Join("\r\n", Enumerable.Range(1, 9).Select(i => "第 " + i + " 行要求"));
                tool.TestConnection();
                Check.Pump(() => !tool.IsTesting);
                Check.Render(() => tool.CreatePage(), "AI设置页-测试成功", 760, 1400);
                tool.TestConnection();
                Check.Pump(() => !tool.IsTesting);
                Check.Render(() => tool.CreatePage(), "AI设置页-测试失败", 640, 700);
            }
        }

        public static void 打字时输入框不被换掉()
        {
            Theme.Load();
            using (var tool = Fresh(true))
            using (var source = new System.Windows.Interop.HwndSource(new System.Windows.Interop.HwndSourceParameters("t") { Width = 1, Height = 1, WindowStyle = Native.WS_POPUP }))
            {
                var page = tool.CreatePage();
                source.RootVisual = page;
                Check.Pump(() => false, 100);
                List<TextBox> Inputs() => Find<TextBox>(page).Where(t => !t.IsReadOnly).ToList();
                var before = Inputs();
                Check.Equal(9, before.Count, "输入框个数");
                before[2].Text = "新的要求";
                tool.TestConnection();
                Check.Pump(() => !tool.IsTesting, 8000);
                Check.Pump(() => false, 50);
                Check.That(tool.TestError != null && before.SequenceEqual(Inputs()), "测试结果出来后还是原来的输入框");
                Check.Equal("新的要求", settings.TranslateCommandPrompt());
                before[0].Text = "https://b.com";
                source.RootVisual = null;
                Check.That(Check.Pump(() => SettingsFile.Load("ai.json").Dict().Str("baseURL") == "https://b.com", 300), "离开页面马上存");
            }
        }

        private static string TranslateCommandPrompt(this AISettings s) => s.Commands.First(c => c.IsTranslate).Prompt;

        public static void 小窗口外观()
        {
            ResultView View(Action<ResultView> fill)
            {
                var v = new ResultView("翻译", () => { }, () => { });
                v.SetResourceReference(Panel.BackgroundProperty, "Popup");
                fill(v);
                return v;
            }
            Check.Render(() => View(v => { }), "AI小窗口-等待", 420, 290);
            Check.Render(() => View(v => v.ShowError("接口返回了错误（状态码 401，密钥不对或已失效）：{\"error\":{\"message\":\"Incorrect API key provided\"}}")), "AI小窗口-出错", 420, 290);
            Check.Render(() => View(v => v.ShowText(string.Join("\n", Enumerable.Range(1, 20).Select(i => $"第 {i} 段：The quick brown fox jumps over the lazy dog，长一点会自动换行。")),
                "这个模型不接受现在选的思考等级，这次没有带这个设置。可以到“AI 助手”页换一档，或选“不指定”。服务的原话：Unsupported value", true)), "AI小窗口-结果", 420, 290);
        }
    }

    /// 要在登录的桌面会话里跑。不真的按键：把"按键"换成直接往剪贴板里写，结束后剪贴板恢复原样。
    public static class TextAIClipboardTests
    {
        private static uint Sequence => Native.GetClipboardSequenceNumber();

        private static string Text()
        {
            if (!SystemClipboard.Open(Shell.Window)) return "打不开";
            try { return SystemClipboard.ReadText(); }
            finally { Native.CloseClipboard(); }
        }

        private static void WithClipboard(Action body)
        {
            TextAIToolTests.OnUiThread();
            var saved = SystemClipboard.Snapshot();
            if (saved == null) throw new Exception("剪贴板存不下来，跳过，免得弄丢用户的内容");
            var press = SelectedText.Press;
            try { body(); }
            finally
            {
                SelectedText.Press = press;
                SelectedText.PutBack(saved);
            }
        }

        private static string Read(Func<Task> app)
        {
            SelectedText.Press = key => { var ignored = app(); return true; };
            var task = SelectedText.ReadViaCopy(false);
            return Check.Wait(task);
        }

        public static void 取字后剪贴板恢复原样() => WithClipboard(() =>
        {
            SystemClipboard.SetText("用户原来的内容", isTemporary: true);
            Check.Equal("选中的", Read(async () => { await Task.Delay(60); SystemClipboard.SetText("选中的", isTemporary: true); }));
            Check.Equal("用户原来的内容", Text());

            // 先清空，过一会儿才放文字，放完又补一次
            bool placed = false;
            var late = Read(async () =>
            {
                SystemClipboard.Restore(new List<KeyValuePair<uint, byte[]>>());
                await Task.Delay(120);
                placed = SystemClipboard.SetText("晚到的", isTemporary: true);
                await Task.Delay(35);
                SystemClipboard.SetText("晚到的", isTemporary: true);
            });
            // 桌面上别的软件也在用剪贴板，偶尔会放不进去，那不是这里要测的。
            if (placed) Check.Equal("晚到的", late);
            else Harness.Print("      剪贴板被占用，这一项没有测到");
            Check.Equal("用户原来的内容", Text());

            uint before = Sequence;
            Check.Equal(null, Read(() => Task.CompletedTask));
            Check.Equal(before, Sequence, "什么都没选中时不动剪贴板");
        });

        public static void 替换原文() => WithClipboard(() =>
        {
            SystemClipboard.SetText("用户原来的内容", isTemporary: true);
            string pasted = null;
            SelectedText.Press = key => { Check.Equal((int)'V', key); pasted = Text(); return true; };
            Check.Wait(Done(SelectedText.Replace("一\n二\r\n三")));
            Check.Equal("一\r\n二\r\n三", pasted);
            Check.Equal("用户原来的内容", Text());
        });

        private static async Task<bool> Done(Task task) { await task; return true; }

        public static void 命令行窗口不按中断键()
        {
            foreach (var name in new[] { "WindowsTerminal", "powershell", "Xshell" }) Check.That(SelectedText.IsTerminal("x", name), name);
            Check.That(SelectedText.IsTerminal("ConsoleWindowClass", null) && !SelectedText.IsTerminal("Notepad", "notepad") && !SelectedText.IsTerminal(null, null), "其余判断");
        }
    }
}
