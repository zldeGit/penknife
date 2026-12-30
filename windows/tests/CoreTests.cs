using System.Collections.Generic;

namespace Toolbox.Tests
{
    public static class CoreJsonTests
    {
        public static void 读写一致()
        {
            var text = "{\"a\":[1,2.5,-3e2,true,null],\"b\":{\"c\":\"换行\\n引号\\\"反斜杠\\\\\"}}";
            var value = Json.Parse(text);
            Check.Equal(text.Replace("-3e2", "-300"), Json.Write(value));
        }

        public static void 不合法的要报错()
        {
            foreach (var bad in new[] { "", "{", "[1,]", "{\"a\":}", "01", "1.", "{a:1}", "\"\\x\"", "[1] 2", "nul" })
                Check.That(!Json.TryParse(bad, out _), bad);
        }
    }

    public static class CoreKeyComboTests
    {
        public static void 左右限定的匹配()
        {
            var left = new KeyCombo('J', Mods.Win, leftOnly: Mods.Win);
            Check.That(left.Matches(Mods.Win, 0), "左边按下");
            Check.That(!left.Matches(0, Mods.Win), "右边按下");
            Check.That(!left.Matches(Mods.Win, Mods.Win), "两边同时");
            Check.That(!left.Matches(Mods.Win | Mods.Ctrl, 0), "多按了别的");
            var any = new KeyCombo('J', Mods.Win);
            Check.That(any.Matches(Mods.Win, Mods.Win), "不限时两边都行");
            Check.That(left.Overlaps(any) && !left.Overlaps(new KeyCombo('J', Mods.Win, rightOnly: Mods.Win)), "冲突判断");
        }

        public static void 存取一致()
        {
            var b = ShortcutBindings.Of(new[] { new KeyCombo('A', Mods.Ctrl | Mods.Alt, leftOnly: Mods.Alt), new KeyCombo(0x2C, Mods.None) });
            var again = ShortcutBindings.FromJson(Json.Parse(Json.Write(b.ToJson())));
            Check.Equal(2, again.Values.Count);
            Check.Equal(b.Values[0], again.Values[0]);
            Check.Equal("Ctrl + 左Alt + A", again.Values[0].DisplayString);
            Check.That(b.Replacing(b.Values[0], null).Replacing(b.Values[1], null) == null, "删光后为空");
        }

        public static void 冲突时给出改法()
        {
            var next = new KeyCombo('J', Mods.Ctrl);
            var used = new KeyCombo('J', Mods.Ctrl, leftOnly: Mods.Ctrl);
            Check.Equal(new KeyCombo('J', Mods.Ctrl, rightOnly: Mods.Ctrl), ShortcutRules.FreeVariant(next, o => !o.Overlaps(used)));
            Check.Equal(null, ShortcutRules.FreeVariant(next, o => !o.Overlaps(next)));
        }

        public static void 命中后重复和松开都拦下()
        {
            var filter = new SideKeyFilter();
            filter.Update(new Dictionary<int, KeyCombo> { [7] = new KeyCombo('J', Mods.Alt, rightOnly: Mods.Alt) });
            Check.Equal(SideKeyFilter.Kind.Pass, filter.Handle('J', true, () => new[] { Mods.Alt, Mods.None }).Kind);
            var hit = filter.Handle('J', true, () => new[] { Mods.None, Mods.Alt });
            Check.That(hit.Kind == SideKeyFilter.Kind.Trigger && hit.Id == 7, "触发");
            Check.Equal(SideKeyFilter.Kind.Consume, filter.Handle('J', true, () => new[] { Mods.None, Mods.None }).Kind);
            Check.Equal(SideKeyFilter.Kind.Consume, filter.Handle('J', false, null).Kind);
            Check.Equal(SideKeyFilter.Kind.Pass, filter.Handle('J', false, null).Kind);
        }
    }

    public static class CoreSystemTests
    {
        public static void 系统热键登记和冲突()
        {
            Check.NeedsDesktop();
            var center = HotKeyCenter.Shared;
            var a = new KeyCombo(0x85, Mods.Ctrl | Mods.Alt | Mods.Shift);
            var first = center.Update(null, ShortcutBindings.Of(new[] { a }), () => { });
            Check.Equal(0, first.Failed.Count, "第一次登记");
            var second = center.Update(null, ShortcutBindings.Of(new[] { a }), () => { });
            Check.Equal(1, second.Failed.Count, "重复登记");
            center.Suspend();
            center.Resume();
            center.Unregister(first);
            Check.That(center.CanRegister(a, null), "释放后可再用");
        }

        public static void 密钥存取()
        {
            Check.NeedsDesktop();
            var name = AISettings.KeyAccount + "-x";
            Check.That(SecretStore.Read(name) == null, "一开始没有");
            Check.That(SecretStore.Write(name, "测试 key-123"), "写入");
            Check.Equal("测试 key-123", SecretStore.Read(name));
            Check.That(SecretStore.Write(name, null) && SecretStore.Read(name) == null, "删除");
            Check.That(SecretStore.Write(name, null), "删不存在的也算成功");
        }

        public static void 图片格式往返()
        {
            var pixels = new byte[] { 1, 2, 3, 255, 10, 20, 30, 255, 40, 50, 60, 255, 70, 80, 90, 255, 5, 6, 7, 255, 8, 9, 10, 255 };
            var image = System.Windows.Media.Imaging.BitmapSource.Create(3, 2, 96, 96, System.Windows.Media.PixelFormats.Bgr32, null, pixels, 12);
            foreach (var back in new[] { Images.FromDib(Images.ToDib(image)), Images.Decode(Images.ToPng(image)) })
            {
                var data = Images.ToBgra(back);
                for (int i = 0; i < data.Length; i++) if (i % 4 != 3) Check.Equal(pixels[i], data[i], "第 " + i + " 个字节");
            }
            Check.That(Images.Decode(new byte[] { 1, 2, 3 }) == null, "坏数据返回空");
        }
    }
}

namespace Toolbox.Tests
{
    public static class CorePanelTests
    {
        /// 界面框架会偷偷去掉"分层窗口"标志，去掉后透明度和鼠标穿透都不起作用，而且不报错。
        public static void 分层标志没有被去掉()
        {
            var through = new FloatingPanel(takesFocus: false, clickThrough: true) { Width = 100, Height = 40 };
            var normal = new FloatingPanel { Width = 100, Height = 40 };
            try
            {
                foreach (var p in new[] { through, normal }) new System.Windows.Interop.WindowInteropHelper(p).EnsureHandle();
                long Style(FloatingPanel p) => (long)Native.GetWindowLongPtr(p.Handle, Native.GWL_EXSTYLE);
                Check.That((Style(through) & (Native.WS_EX_LAYERED | Native.WS_EX_TRANSPARENT)) == (Native.WS_EX_LAYERED | Native.WS_EX_TRANSPARENT), "鼠标穿透");
                Check.That((Style(normal) & Native.WS_EX_LAYERED) == 0, "普通小窗口不分层");
                normal.SetWindowOpacity(0.5);
                Check.That(Native.GetLayeredWindowAttributes(normal.Handle, out _, out byte alpha, out _) && alpha == 128, "透明度生效");
                Check.That(!FrontWindow.IsProtected(normal.Handle), "自己的窗口不算受保护");
            }
            finally { through.Close(); normal.Close(); }
        }

        public static void 透明图放进剪贴板时垫白底()
        {
            var image = System.Windows.Media.Imaging.BitmapSource.Create(2, 1, 96, 96, System.Windows.Media.PixelFormats.Bgra32, null, new byte[] { 0, 0, 0, 0, 0, 0, 200, 128 }, 8);
            var dib = Images.ToDib(image);
            Check.Equal("255,255,255,255,127,127,227,255", string.Join(",", System.Linq.Enumerable.Skip(dib, 40)));
        }
    }
}

namespace Toolbox.Tests
{
    public static class CoreSideKeyTests
    {
        public static void 没收到松开时下一次仍然有效()
        {
            var filter = new SideKeyFilter();
            filter.Update(new Dictionary<int, KeyCombo> { [1] = new KeyCombo('J', Mods.Alt, leftOnly: Mods.Alt) });
            System.Func<Mods[]> left = () => new[] { Mods.Alt, Mods.None };
            Check.Equal(SideKeyFilter.Kind.Trigger, filter.Handle('J', true, left, 1000).Kind);
            Check.Equal(SideKeyFilter.Kind.Consume, filter.Handle('J', true, left, 1500).Kind, "按住不放");
            Check.Equal(SideKeyFilter.Kind.Trigger, filter.Handle('J', true, left, 9000).Kind, "隔了很久是新按的");
        }
    }
}

namespace Toolbox.Tests
{
    public static class CoreSettingsTests
    {
        public static void 读不出来的设置不会被默认值盖掉()
        {
            const string name = "locked-test.json";
            SettingsFile.Save(name, new Dictionary<string, object> { ["a"] = 1.0 });
            var path = SettingsFile.PathOf(name);
            using (new System.IO.FileStream(path, System.IO.FileMode.Open, System.IO.FileAccess.Read, System.IO.FileShare.None))
                Check.That(SettingsFile.Load(name) == null, "被占用时读不出来");
            Check.That(SettingsFile.Save(name, new Dictionary<string, object> { ["a"] = 2.0 }), "之后能存");
            Check.Equal(1, Json.Parse(System.IO.File.ReadAllText(path + ".old")).Dict().Int("a"), "原来那份留了底");
            Check.Equal(2, SettingsFile.Load(name).Dict().Int("a"));
        }
    }
}

namespace Toolbox.Tests
{
    public static class CorePanelSizeTests
    {
        /// 真的显示出来（放在屏幕外、不抢焦点），看窗口最后有多大。离屏画图测不出这一类问题。
        public static void 没指定大小的小窗口跟着内容走()
        {
            Check.NeedsDesktop();
            var shot = new Shot(System.Windows.Media.Imaging.BitmapSource.Create(300, 200, 96, 96, System.Windows.Media.PixelFormats.Bgr32, null, new byte[300 * 200 * 4], 1200), new RECT(0, 0, 300, 200), 1);
            var contents = new Dictionary<string, System.Windows.FrameworkElement>
            {
                ["按钮条"] = CaptureBar.Build(new AnnotationState(), a => { }, () => { }),
                ["问 AI"] = AskAIPanel.Build(shot, AICommand.Presets(), true, (a, b) => { }, () => { }),
                ["提示条"] = Ui.Text("已复制到剪贴板"),
            };
            var display = Displays.AtCursor();
            var area = new RECT(-20000, -20000, -17000, -18000);
            var away = new Display { Handle = display.Handle, Scale = display.Scale, Bounds = area, Work = area };
            foreach (var pair in contents)
            {
                var panel = new FloatingPanel(takesFocus: false) { Content = pair.Value };
                try
                {
                    panel.ShowOn(away, (s, a) => new POINT(a.Left + 300, a.Top + 300));
                    Check.Pump(() => false, 300);
                    var now = panel.PixelBounds;
                    var need = pair.Value.DesiredSize;
                    Harness.Print($"      {pair.Key}：窗口 {now.Width}×{now.Height} 像素，内容 {need.Width:F0}×{need.Height:F0} 点，缩放 {display.Scale}");
                    Check.That(System.Math.Abs(now.Width - need.Width * display.Scale) <= 2 && System.Math.Abs(now.Height - need.Height * display.Scale) <= 2, pair.Key + " 的窗口正好装下内容");
                    Check.That(now.Height < 400 * display.Scale, pair.Key + " 没有被撑大");
                }
                finally { panel.Close(); }
            }
        }

        public static void 贴图显示出来后大小位置不变()
        {
            Check.NeedsDesktop();
            foreach (var size in new[] { new Native.SIZE(600, 400), new Native.SIZE(37, 21) })
            {
                var rect = new RECT(-19000, -19000, -19000 + size.cx, -19000 + size.cy);
                var image = System.Windows.Media.Imaging.BitmapSource.Create(size.cx, size.cy, 96, 96, System.Windows.Media.PixelFormats.Bgr32, null, new byte[size.cx * size.cy * 4], size.cx * 4);
                var pin = new PinnedImage(new Shot(image, rect, Displays.AtCursor().Scale));
                try
                {
                    pin.ShowInPlace();
                    Check.Pump(() => false, 300);
                    Check.That(pin.IsVisible && pin.PixelBounds.Same(rect), $"应在 {rect}，实际 {pin.PixelBounds}");
                    Check.That(Native.GetForegroundWindow() != pin.Handle, "没有抢走焦点");
                    pin.SetWindowOpacity(0.5);
                    Check.That(Native.GetLayeredWindowAttributes(pin.Handle, out _, out byte alpha, out _) && alpha == 128, "显示着也能调透明度");
                }
                finally { pin.Close(); }
            }
        }
    }
}
