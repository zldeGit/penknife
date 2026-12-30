using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace Toolbox.Tests
{
    public static class ClipboardDevToolsTests
    {
        private static string Titles(string text) => string.Join("|", DevTools.Conversions(text).Select(c => c.Title));
        private static string Result(string text) => DevTools.Conversions(text)[0].Result;
        private static string B64(string s) => Convert.ToBase64String(Encoding.UTF8.GetBytes(s));

        public static void 时间戳()
        {
            var expected = DateTimeOffset.FromUnixTimeSeconds(1700000000).LocalDateTime.ToString("yyyy-MM-dd HH:mm:ss");
            Check.Equal(expected, Result(" 1700000000\n"));
            Check.Equal(expected, Result("1700000000123"));
            foreach (var bad in new[] { "0000000001", "9999999999", "13800138000", "170000000", "１７００００００００", "1700000000.5" })
                Check.Equal("", Titles(bad), bad);
        }

        public static void JSON排版不改内容()
        {
            Check.Equal("格式化 JSON", Titles("{\"b\":1.0,\"a\":[]}"));
            Check.Equal("{\r\n  \"b\": 1.0,\r\n  \"a\": [],\r\n  \"c\": [\r\n    1,\r\n    \"x, {y}: \\\"\"\r\n  ]\r\n}", Result("{\"b\":1.0,\"a\":[ ],\"c\":[1,\"x, {y}: \\\"\"]}"));
            Check.Equal("压成一行", Titles("{\r\n \"a\" : 1\r\n}"));
            Check.Equal("{\"a\":1}", Result("{\r\n \"a\" : 1\r\n}"));
            Check.Equal("格式化 JSON|还原 \\u 转义", Titles("{\"a\":\"\\u4e2d\"}"));
            Check.Equal("{\r\n  \"a\": \"中\"\r\n}", DevTools.Conversions("{\"a\":\"\\u4e2d\"}")[1].Result);
            foreach (var bad in new[] { "{a:1}", "[1,]", "{}x", "\"abc\"", "[" }) Check.Equal("", Titles(bad), bad);
        }

        public static void Base64只认可读的文字()
        {
            Check.Equal("你好，世界", Result(B64("你好，世界")));
            Check.Equal("hello world", Result(B64("hello world").TrimEnd('=')), "省略等号");
            Check.Equal("ab?>ab?>~~", Result(B64("ab?>ab?>~~").Replace('+', '-').Replace('/', '_')), "网址变体");
            foreach (var bad in new[] { "password", "Password", "PASSWORD", "12345678", "1234567890123456", "getUserName", "AppDelegate", "clipboard-history", "iPhone15ProMax",
                "d41d8cd98f00b204e9800998ecf8427e", "aGVs bG8gd29ybGQ=", "aGVsbG8g=d29ybGQ", "aGk=", B64("\u0001\u0002\u0003\u0004\u0005\u0006") })
                Check.Equal("", Titles(bad), bad);
        }

        public static void 网址和转义()
        {
            Check.Equal("https://a.cn/?q=中文&b=1+2", Result("https://a.cn/?q=%E4%B8%AD%E6%96%87&b=1+2"));
            Check.Equal("涨了 100", Result("涨了%20100"));
            foreach (var bad in new[] { "100%", "增长 5% 左右", "%E4%B8", "%41 和 100%", "https://a.cn/" }) Check.Equal("", Titles(bad), bad);
            Check.Equal("错误：中文😀\\n", Result("错误：\\u4e2d\\u6587\\ud83d\\ude00\\n"));
            foreach (var bad in new[] { "\\u4e2", "C:\\users\\a", "\\uZZZZ" }) Check.Equal("", Titles(bad), bad);
            Check.Equal("网址解码|还原 \\u 转义", Titles("%41 \\u4e2d"));
        }

        public static void JWT()
        {
            string Part(string s) => B64(s).TrimEnd('=').Replace('+', '-').Replace('/', '_');
            var token = Part("{\"alg\":\"HS256\",\"typ\":\"JWT\"}") + "." + Part("{\"name\":\"张三\",\"iat\":1700000000,\"exp\":1e300}") + ".c2ln";
            Check.Equal("解析 JWT", Titles(token));
            Check.That(Result(token).StartsWith("头部：\r\n{\r\n  \"alg\": \"HS256\",") && Result(token).Contains("\"name\": \"张三\""), Result(token));
            Check.That(Result(token).EndsWith("签发时间：" + DevTools.TimestampToDate("1700000000")), "时间");
            var odd = Part("{\"alg\":\"HS256\"}") + "." + Part("{\"iat\":-1e11,\"exp\":\"明天\"}") + ".x";
            Check.That(!Result(odd).Contains("签发时间"), "离谱的时间不换算，也不出错");
            foreach (var bad in new[] { "www.example.com", "1.2.3", "a..b", Part("{\"x\":1}") + "." + Part("{}") + ".x" }) Check.Equal("", Titles(bad), bad);
        }

        public static void 太长的不识别() => Check.Equal("", Titles("[" + new string(' ', DevTools.MaxLength) + "]"));
    }

    public static class ClipboardStoreTests
    {
        internal static void Clean()
        {
            // 正式程序在消息循环里跑，await 之后会回到界面线程；测试里要自己装上，否则会跑到别的线程去。
            System.Threading.SynchronizationContext.SetSynchronizationContext(new System.Windows.Threading.DispatcherSynchronizationContext());
            Directory.CreateDirectory(SettingsFile.Directory);
            foreach (var f in new[] { ClipboardStore.HistoryFile, "clipboard.json" }) File.Delete(SettingsFile.PathOf(f));
            if (Directory.Exists(ClipboardStore.ImagesDirectory)) Directory.Delete(ClipboardStore.ImagesDirectory, true);
        }

        public static byte[] Png(int width, int height, byte shade)
        {
            var pixels = Enumerable.Range(0, width * height * 4).Select(i => i % 4 == 3 ? (byte)255 : (byte)(shade + i / 4 * 200 / (width * height))).ToArray();
            return Images.ToPng(BitmapSource.Create(width, height, 96, 96, PixelFormats.Bgra32, null, pixels, width * 4));
        }

        public static ClipboardItem AddImage(ClipboardStore store, byte shade, int width = 6, int height = 4)
        {
            store.AddImage(ClipboardStore.SaveImage(Png(width, height, shade), width, height));
            return store.Items[0];
        }

        private static int FileCount => Directory.GetFiles(ClipboardStore.ImagesDirectory).Length;

        public static void 去重和上限()
        {
            Clean();
            using (var store = new ClipboardStore())
            {
                var first = store.AddText("第一条");
                store.TogglePin(first);
                for (int i = 0; i < 205; i++) store.AddText("文字" + i);
                Check.Equal(201, store.Items.Count, "200 条加 1 条置顶");
                Check.That(store.Items.Contains(first) && store.Items.All(i => i.Text != "文字4") && store.Items.Any(i => i.Text == "文字5"), "从最旧的删，置顶的留着");
                Check.That(store.AddText("第一条") == first && first.IsPinned && store.Items[0] == first && store.Items.Count == 201, "重复的挪到最上面，仍然置顶");

                for (byte i = 0; i < 32; i++) AddImage(store, i);
                Check.Equal(30, store.Items.Count(i => i.IsImage));
                Check.Equal(30, FileCount, "被清掉的图片文件也删了");
                AddImage(store, 10);
                Check.Equal(30, store.Items.Count(i => i.IsImage), "同一张图不重复记");
                Check.Equal(30, FileCount);
                store.Remove(store.Items[0]);
                Check.Equal(29, FileCount);
                store.Clear(keepPinned: true);
                Check.That(store.Items.Single() == first && FileCount == 0, "清空时保留置顶的");
                store.Clear(keepPinned: false);
                Check.Equal(0, store.Items.Count);
            }
        }

        public static void 存取往返()
        {
            Clean();
            ClipboardItem image, lost;
            using (var store = new ClipboardStore())
            {
                store.AddText("带表情😀和\r\n换行\t\"引号\"");
                image = AddImage(store, 1);
                store.TogglePin(image);
                lost = AddImage(store, 2);
            }
            File.Delete(ClipboardStore.PathOf(lost));
            File.WriteAllText(Path.Combine(ClipboardStore.ImagesDirectory, "没人要的.png"), "x");
            using (var store = new ClipboardStore())
            {
                Check.Equal(2, store.Items.Count, "图片文件没了的不要");
                var again = store.Items[0];
                Check.That(again.IsImage && again.IsPinned && again.Width == 6 && again.Height == 4 && again.ImageHash == image.ImageHash && again.Id == image.Id, "图片字段");
                Check.That(Math.Abs((again.Date - image.Date).TotalSeconds) < 1.01, "时间");
                Check.Equal("带表情😀和\r\n换行\t\"引号\"", store.Items[1].Text);
                Check.Equal(1, FileCount, "没人认领的图片文件清掉");
            }
        }

        public static void 过一秒自动存盘()
        {
            Clean();
            using (var store = new ClipboardStore())
            {
                store.AddText("a");
                Check.That(!File.Exists(SettingsFile.PathOf(ClipboardStore.HistoryFile)), "不是当场就写");
                Check.That(Check.Pump(() => File.Exists(SettingsFile.PathOf(ClipboardStore.HistoryFile))), "一会儿之后写了");
            }
        }

        public static void 历史文件里的怪内容()
        {
            Clean();
            SettingsFile.Save(ClipboardStore.HistoryFile, new object[] { 1, null, new Dictionary<string, object> { ["kind"] = "text" }, new Dictionary<string, object> { ["kind"] = "text", ["text"] = "好的" },
                new Dictionary<string, object> { ["kind"] = "image", ["imageFileName"] = "..\\clipboard-history.json" } });
            using (var store = new ClipboardStore()) Check.Equal("好的", store.Items.Single().Text);
        }

        public static void 保存密钥时删掉相同的记录()
        {
            Clean();
            using (var tool = new ClipboardTool())
            {
                tool.Store.AddText("  secret-12345\n");
                tool.Store.AddText("别的");
                tool.Store.SaveNow();
                // SetKey 会写凭据管理器，普通 ssh 会话里写不了，但通知照样会发。
                AISettings.Shared.SetKey("secret-12345");
                AISettings.Shared.SetKey("");
                Check.Equal("别的", tool.Store.Items.Single().Text);
                Check.That(!File.ReadAllText(SettingsFile.PathOf(ClipboardStore.HistoryFile)).Contains("secret-12345"), "马上存盘");
            }
        }

        public static void 关机时补存()
        {
            Clean();
            using (var tool = new ClipboardTool())
            {
                tool.Store.AddText("关机前");
                Shell.RaiseMessage(Native.WM_QUERYENDSESSION, IntPtr.Zero, IntPtr.Zero);
                Check.That(File.ReadAllText(SettingsFile.PathOf(ClipboardStore.HistoryFile)).Contains("关机前"), "已存");
            }
        }

        public static void 暂停会记住()
        {
            Clean();
            using (var tool = new ClipboardTool()) { Check.That(!tool.IsPaused, "默认不暂停"); tool.SetPaused(true); }
            using (var tool = new ClipboardTool()) Check.That(tool.IsPaused, "重开后还是暂停");
        }
    }

    public static class ClipboardWatcherTests
    {
        public static void 文字还是图片()
        {
            Check.That(ClipboardWatcher.IsTextWanted("表格里的字", true), "表格");
            Check.That(!ClipboardWatcher.IsTextWanted(" https://a.cn/x.png ", true), "图片带网址");
            Check.That(ClipboardWatcher.IsTextWanted("https://a.cn/x.png", false), "只有网址");
            Check.That(!ClipboardWatcher.IsTextWanted(" \r\n", false) && !ClipboardWatcher.IsTextWanted(null, true), "空白");
        }

        public static void 透明度全是零的图()
        {
            ClipboardStoreTests.Clean();
            // 一张 2×1、带透明度说明的 DIB，透明度字节全是 0。
            var dib = new byte[124 + 8];
            void Put(int at, uint v) => BitConverter.GetBytes(v).CopyTo(dib, at);
            Put(0, 124); Put(4, 2); Put(8, 1); Put(12, 1 | 32u << 16); Put(16, 3); Put(20, 8);
            Put(40, 0xFF0000); Put(44, 0xFF00); Put(48, 0xFF); Put(52, 0xFF000000); Put(56, 0x73524742);
            dib[124] = 10; dib[125] = 20; dib[126] = 30;
            var item = ClipboardWatcher.SaveImage(new ClipboardCapture { Dib = dib });
            var pixels = Images.ToBgra(new FormatConvertedBitmap(Images.Decode(File.ReadAllBytes(ClipboardStore.PathOf(item))), PixelFormats.Bgra32, null, 0));
            Check.Equal("10,20,30,255", string.Join(",", pixels.Take(4)));
            Check.Equal(null, ClipboardWatcher.SaveImage(new ClipboardCapture { Png = new byte[] { 1, 2, 3 } }), "解不开的不记");
        }

        /// 要在已登录的桌面上跑（SESSION=1）。用户的剪贴板先存后还，测试内容都带"别记录"以外的正常标记。
        public static void 真实剪贴板()
        {
            if (System.Diagnostics.Process.GetCurrentProcess().SessionId == 0) { Harness.Print("      跳过：需要桌面会话"); return; }
            var saved = SystemClipboard.Snapshot();
            if (saved == null) { Harness.Print("      跳过：用户的剪贴板内容没法完整备份"); return; }
            ClipboardStoreTests.Clean();
            try
            {
                using (var tool = new ClipboardTool())
                {
                    var items = tool.Store.Items;
                    bool Wait(Func<bool> until) => Check.Pump(until, 3000);
                    void Quiet(int expected, string what) { Check.Pump(() => false, 350); Check.Equal(expected, items.Count, what); }

                    var watch = System.Diagnostics.Stopwatch.StartNew();
                    SystemClipboard.SetText("测试一");
                    Check.That(Wait(() => items.Count == 1) && items[0].Text == "测试一", "记文字");
                    Harness.Print($"      复制到记下用时 {watch.ElapsedMilliseconds}ms");
                    for (int i = 0; i < 5; i++) SystemClipboard.SetText("连续" + i);
                    Quiet(2, "连着变只记最后一次");
                    Check.Equal("连续4", items[0].Text);

                    SystemClipboard.SetText("自己写的", ignore: true);
                    SystemClipboard.SetText("临时", isTemporary: true);
                    Quiet(2, "声明不记的");
                    SystemClipboard.SetText(new string('长', ClipboardStore.MaxTextLength + 1));
                    Quiet(2, "超长的");
                    SystemClipboard.SetText("  \r\n ");
                    Quiet(2, "空白的");

                    var png = ClipboardStoreTests.Png(20, 10, 3);
                    SystemClipboard.SetImage(Images.Decode(png), png);
                    Check.That(Wait(() => items.Count == 3) && items[0].IsImage && items[0].Width == 20 && items[0].Height == 10, "记 PNG 图片");
                    SystemClipboard.SetImage(Images.Decode(ClipboardStoreTests.Png(30, 10, 9)), null);
                    Check.That(Wait(() => items.Count == 4) && items[0].Width == 30, "记 DIB 图片");
                    SystemClipboard.SetImage(Images.Decode(png), new byte[] { 1, 2, 3 });
                    Quiet(4, "坏的 PNG");

                    // 从历史里取出来放回剪贴板：内容要对，且不会再记一遍。
                    Check.Equal(null, Check.Wait(ClipboardPanel.Copy(items[1])));
                    Check.That(SystemClipboard.Open(Shell.Window), "打开");
                    var back = SystemClipboard.ReadBytes(SystemClipboard.Png);
                    Native.CloseClipboard();
                    Check.That(back != null && back.SequenceEqual(png), "图片放回剪贴板");
                    Quiet(4, "放回去的不再记");

                    tool.SetPaused(true);
                    SystemClipboard.SetText("暂停时");
                    Quiet(4, "暂停");
                    tool.SetPaused(false);
                    Quiet(4, "恢复后不补记");
                    SystemClipboard.SetText("恢复后");
                    Check.That(Wait(() => items.Count == 5), "恢复记录");
                }
            }
            finally { SystemClipboard.Restore(saved); }
        }
    }

    public static class ClipboardUiTests
    {
        private static ClipboardStore Sample()
        {
            ClipboardStoreTests.Clean();
            var store = new ClipboardStore();
            store.AddText("最旧的一条");
            store.AddText("%E4%B8%AD%E6%96%87 \\u4e2d\\u6587");
            store.AddText(string.Concat(Enumerable.Repeat("这是一段很长的文字，用来看两行以后怎么省略。", 20)));
            ClipboardStoreTests.AddImage(store, 5, 40, 300);
            ClipboardStoreTests.AddImage(store, 20, 1600, 900);
            store.AddText("1700000000");
            store.AddText("  {\"name\":\"\\u5f20\\u4e09\",\"list\":[1,2,3],\"url\":\"https://example.com/a/very/long/path/without/any/space/at/all/index.html\"}");
            store.AddText("普通文字");
            store.TogglePin(store.AddText("常用的地址：上海市浦东新区"));
            store.AddText("第一行\r\n第二行\r\n第三行");
            return store;
        }

        /// 放进一个不显示的窗口来源里排版。
        private static void Host(ClipboardList list, Action body)
        {
            using (var source = new HwndSource(new HwndSourceParameters("list") { Width = 1, Height = 1, WindowStyle = Native.WS_POPUP }))
            {
                source.SizeToContent = SizeToContent.Manual;
                source.RootVisual = list.Root;
                Layout(list);
                body();
            }
        }

        private static void Layout(ClipboardList list)
        {
            list.Root.Measure(new Size(540, 460));
            list.Root.Arrange(new Rect(0, 0, 540, 460));
            list.Root.UpdateLayout();
        }

        public static void 列表的外观()
        {
            using (var store = Sample())
            {
                Check.Render(() => { var l = new ClipboardList(store); l.Reset(); return l.Root; }, "列表", 540, 460);
                Check.Render(() => { var l = new ClipboardList(store); l.Reset(); l.Select(store.Items.First(i => i.Width == 1600)); return l.Root; }, "列表-选中图片", 540, 460);
                Check.Render(() => { var l = new ClipboardList(store); l.Reset(); l.Search.Text = "没有这个词"; return l.Root; }, "列表-没找到", 540, 460);
                store.Clear(false);
                Check.Render(() => { var l = new ClipboardList(store); l.Reset(); return l.Root; }, "列表-空", 540, 460);
            }
        }

        public static void 设置页的外观()
        {
            ClipboardStoreTests.Clean();
            using (var tool = new ClipboardTool())
            {
                tool.Store.AddText("a");
                Check.Render(tool.CreatePage, "设置页", 760, 700);
            }
        }

        public static void 右键菜单()
        {
            using (var store = Sample())
            {
                var list = new ClipboardList(store);
                list.Reset();
                Host(list, () =>
                {
                    string Names(ClipboardItem i) => string.Join(",", list.MenuItems(i).Select(m => m is MenuItem x ? Ui.TitleOf(x) : "-"));
                    Check.Equal("粘贴,取消置顶,让 AI 处理,-,删除", Names(store.Items[1]));
                    Check.Equal("粘贴,置顶,让 AI 处理,-,格式化 JSON,还原 \\u 转义,-,删除", Names(store.Items[3]));
                    Check.Equal("粘贴,置顶,-,删除", Names(store.Items.First(i => i.IsImage)));
                });
            }
        }

        public static void 选择搜索和删除()
        {
            using (var store = Sample())
            {
                var list = new ClipboardList(store);
                store.Changed += list.Refresh;
                list.Reset();
                Host(list, () =>
                {
                    Check.That(list.Selected.IsPinned, "置顶的在最前面");
                    list.Move(-1);
                    Check.Equal(0, list.List.SelectedIndex);
                    list.Move(1);
                    var second = list.Selected;
                    Check.Equal("第一行\r\n第二行\r\n第三行", second.Text);
                    store.Remove(second);
                    Check.That(list.List.SelectedIndex == 1 && list.Selected.Text == "普通文字", "删掉后选下一条");
                    list.Move(100);
                    Check.Equal("最旧的一条", list.Selected.Text);
                    list.Search.Text = "HTTPS";
                    Check.That(list.List.Items.Count == 1 && list.Selected.Text.Contains("example"), "搜索不分大小写，选中落到第一条");
                    list.Search.Text = "图片";
                    Check.Equal(2, list.List.Items.Count, "搜“图片”能找到图片");
                });
            }
        }

        private static IEnumerable<T> Find<T>(DependencyObject root) where T : DependencyObject
        {
            for (int i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
            {
                var child = VisualTreeHelper.GetChild(root, i);
                if (child is T hit) yield return hit;
                foreach (var deeper in Find<T>(child)) yield return deeper;
            }
        }

        /// 直接把事件交给控件，不经过系统，不影响正在用电脑的人。
        public static void 按键和点击()
        {
            using (var store = Sample())
            {
                var list = new ClipboardList(store);
                store.Changed += list.Refresh;
                var pasted = new List<string>();
                string converted = null;
                list.OnPaste = i => pasted.Add(i.Text);
                list.OnConvert = c => converted = c.Title;
                list.Reset();
                Host(list, () =>
                {
                    var source = PresentationSource.FromVisual(list.Root);
                    bool Press(System.Windows.Input.Key key)
                    {
                        var e = new System.Windows.Input.KeyEventArgs(System.Windows.Input.Keyboard.PrimaryDevice, source, 0, key) { RoutedEvent = System.Windows.Input.Keyboard.PreviewKeyDownEvent };
                        list.Search.RaiseEvent(e);
                        return e.Handled;
                    }
                    Check.That(Press(System.Windows.Input.Key.Down) && list.List.SelectedIndex == 1, "向下");
                    Check.That(Press(System.Windows.Input.Key.Enter) && pasted.Single() == list.Selected.Text, "回车粘贴");
                    Check.That(!Press(System.Windows.Input.Key.ImeProcessed) && !Press(System.Windows.Input.Key.A) && pasted.Count == 1, "拼字和打字不拦");

                    Button Named(string name) => Find<Button>(list.List).First(b => System.Windows.Automation.AutomationProperties.GetName(b) == name);
                    Named("转成时间").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    Check.Equal("转成时间", converted);
                    Named("取消置顶").RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                    Layout(list);
                    Check.That(store.Items.All(i => !i.IsPinned) && !Find<Button>(list.List).Any(b => (string)b.ToolTip == "取消置顶"), "取消置顶后界面跟着变");
                    Check.That(Find<Button>(list.List).All(b => !b.Focusable) && !Find<ListBoxItem>(list.List).Any(i => i.Focusable), "焦点只能在搜索框");
                });
            }
        }

        public static void 改别的条目时不乱滚()
        {
            ClipboardStoreTests.Clean();
            using (var store = new ClipboardStore())
            {
                for (int i = 0; i < 100; i++) store.AddText("第 " + i + " 条");
                var list = new ClipboardList(store);
                store.Changed += list.Refresh;
                list.Reset();
                Host(list, () =>
                {
                    var scroll = Find<ScrollViewer>(list.List).First();
                    scroll.ScrollToVerticalOffset(1000);
                    Layout(list);
                    store.Remove(store.Items[40]);
                    Layout(list);
                    Check.That(Math.Abs(scroll.VerticalOffset - 1000) < 1, "删除后停在原处，实际 " + scroll.VerticalOffset);
                    store.AddText("新复制的");
                    Layout(list);
                    Check.That(Math.Abs(scroll.VerticalOffset - 1000) < 1 && list.Selected.Text == "第 99 条", "来了新内容也不动，实际 " + scroll.VerticalOffset);
                    list.Move(1);
                    Layout(list);
                    Check.That(scroll.VerticalOffset < 100, "按方向键时回到选中的那条");
                    scroll.ScrollToVerticalOffset(1000);
                    Layout(list);
                    list.Reset();
                    Layout(list);
                    Check.That(scroll.VerticalOffset < 1 && list.List.SelectedIndex == 0, "重新打开时从头开始，实际 " + scroll.VerticalOffset);
                });
            }
        }

        public static void 两百条时的速度()
        {
            ClipboardStoreTests.Clean();
            using (var store = new ClipboardStore())
            {
                for (int i = 0; i < 200; i++) store.AddText(i % 3 == 0 ? "{\"id\":" + i + ",\"text\":\"" + new string('x', 3000) + "\"}" : "第 " + i + " 条 " + new string('字', 500));
                for (byte i = 0; i < 30; i++) ClipboardStoreTests.AddImage(store, i, 400, 300);
                var watch = System.Diagnostics.Stopwatch.StartNew();
                var list = new ClipboardList(store);
                list.Reset();
                Host(list, () =>
                {
                    Harness.Print($"      第一次打开 {watch.ElapsedMilliseconds}ms");
                    int built = Enumerable.Range(0, 230).Count(i => list.List.ItemContainerGenerator.ContainerFromIndex(i) != null);
                    Check.That(built > 0 && built < 40, "只给看得见的建界面，实际建了 " + built);
                    for (int round = 0; round < 3; round++)
                    {
                        list.Release();
                        Layout(list);
                        watch.Restart();
                        list.Reset();
                        Layout(list);
                        Harness.Print($"      再次打开 {watch.ElapsedMilliseconds}ms");
                    }
                    watch.Restart();
                    list.Move(1000);
                    Layout(list);
                    Harness.Print($"      跳到最后一条 {watch.ElapsedMilliseconds}ms");
                    Check.That(list.List.ItemContainerGenerator.ContainerFromIndex(229) != null, "滚到了最后一条");
                    // 上下来回滚，同一行会反复换内容，显示的必须是它现在对应的那一条。
                    for (int at = 229; at >= 0; at -= 7)
                    {
                        list.Select((ClipboardItem)list.List.Items[at]);
                        Layout(list);
                        foreach (var box in Find<ListBoxItem>(list.List))
                        {
                            if (!(list.List.ItemContainerGenerator.ItemFromContainer(box) is ClipboardItem i)) continue;
                            var expected = i.IsImage ? "图片 400 × 300" : i.Preview;
                            Check.That(Find<TextBlock>(box).Any(t => t.Text == expected && t.Visibility == Visibility.Visible), "第 " + at + " 条附近内容对不上");
                        }
                    }
                });
            }
        }

        public static void 真的窗口能建能收()
        {
            ClipboardStoreTests.Clean();
            using (var store = new ClipboardStore())
            {
                // 只建不显示，不打扰正在用电脑的人。
                var watch = System.Diagnostics.Stopwatch.StartNew();
                var panel = new ClipboardPanel(store);
                new WindowInteropHelper(panel).EnsureHandle();
                Harness.Print($"      建窗口 {watch.ElapsedMilliseconds}ms");
                store.AddText("a");
                panel.Finish();
                Check.That(!Application.Current.Windows.OfType<ClipboardPanel>().Any(), "退出时关掉");
            }
        }
    }
}
