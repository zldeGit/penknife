using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;

namespace Toolbox
{
    /// "截图"这个工具：快捷键、框选，以及截完图后的复制、贴图、保存、提取文字、问 AI。
    public sealed class ScreenshotTool : ITool
    {
        public string Id => "screenshot";
        public string Title => "截图";
        public string IconGlyph => Glyphs.Camera;

        private const string FileName = "screenshot.json";
        /// "图片"文件夹下的"截图"。
        public string SaveDirectory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyPictures, Environment.SpecialFolderOption.DoNotVerify), "截图");

        private ShortcutBindings combo;
        private HotKeyCenter.Registration registration;

        private readonly SelectionOverlay overlay = new SelectionOverlay();
        private readonly List<PinnedImage> pins = new List<PinnedImage>();
        /// 刚截完、用户还没选怎么处理的那张图，和它旁边的按钮条。
        private PinnedImage pending;
        private CaptureBar bar;
        private AskAIPanel ask;
        /// 截图前用户正在用的窗口，用完把前台还给它。
        private IntPtr previous;

        public ScreenshotTool()
        {
            var saved = SettingsFile.Load(FileName).Dict();
            combo = ShortcutBindings.FromJson(saved.Get("combo"));
            AnnotationStyles.Set(saved.Int("color", 0), saved.Int("width", 1));
            AnnotationStyles.Changed += Save;
            Register();
        }

        private void Save() => SettingsFile.Save(FileName, new Dictionary<string, object>
        {
            ["combo"] = combo?.ToJson(), ["color"] = AnnotationStyles.ColorIndex, ["width"] = AnnotationStyles.WidthIndex,
        });

        private void SetCombo(ShortcutBindings value)
        {
            combo = value;
            Save();
            Register();
        }

        private void Register() => registration = HotKeyCenter.Shared.Update(registration, combo, Start);

        public void Dispose()
        {
            AnnotationStyles.Changed -= Save;
            HotKeyCenter.Shared.Unregister(registration);
            overlay.Cancel();
            DiscardPending();
            CloseAllPins();
        }

        // MARK: 截图

        public void Start()
        {
            if (overlay.IsActive) return;
            var front = Native.GetForegroundWindow();
            // 上一张图还没处理完就又截图时，前台是我们自己的小窗口，要还的仍是更早那个窗口。
            if (new FloatingPanel[] { pending, bar, ask }.All(w => w == null || w.Handle != front)) previous = front;

            // 在关掉旧图、显示选框之前，把窗口的边界和遮挡顺序记下来。
            var layout = SelectionLayout.Capture();
            DiscardPending();
            Shell.SetCaptureActive(true);
            List<FrozenScreen> screens = null;
            try
            {
                Toast.Close();
                // 等刚关掉的小窗口、提示和点击光圈从画面上消失，再抓屏。
                Native.DwmFlush();
                screens = FrozenScreen.CaptureAll();
                if (screens.Count == 0) throw new InvalidOperationException("没有找到显示器");
                overlay.Begin(screens, layout, Finish);
            }
            catch (Exception e)
            {
                Log.Info("截图失败：" + e);
                // 选框可能已经出来了一半，收拾干净。
                overlay.Cancel();
                screens?.ForEach(s => s.Dispose());
                Shell.SetCaptureActive(false);
                Toast.Show("截图失败，请重试", 2.5);
            }
        }

        private void Finish(Shot shot)
        {
            Shell.SetCaptureActive(false);
            if (shot == null) FrontWindow.Return(previous);
            else Present(shot);
        }

        /// 把刚截的图原地显示出来，并在旁边放上按钮条。
        private void Present(Shot shot)
        {
            var pin = new PinnedImage(shot) { Pending = true, OnCopy = Copy, OnSave = SaveToFile, OnCloseAll = CloseAllPins };
            pins.Add(pin);
            pending = pin;
            void Act(CaptureAction action) => Choose(pin, action);
            bool OnKey(System.Windows.Input.Key key) => CaptureBar.HandleKey(key, pin.State, Act, pin.View.Undo);
            pin.KeyHandler = OnKey;
            // 还没选怎么处理，就用双击或右键菜单把图关掉了：等于取消。
            pin.Closing += (s, e) => { if (pending == pin) FrontWindow.Return(previous); };
            pin.Closed += (s, e) =>
            {
                pins.Remove(pin);
                if (pending == pin) EndPending();
            };
            pin.ShowInPlace();
            bar = new CaptureBar(pin.State, Act, pin.View.Undo, OnKey);
            bar.ShowBeside(pin);
        }

        private void EndPending()
        {
            var pin = pending;
            pending = null;
            pin.Pending = false;
            pin.KeyHandler = null;
            pin.State.Tool = null;
            bar?.Close();
            bar = null;
        }

        private void DiscardPending()
        {
            if (ask != null || pending != null) FrontWindow.Return(previous);
            ask?.Close();
            ask = null;
            var pin = pending;
            if (pin == null) return;
            EndPending();
            pin.Close();
        }

        private void CloseAllPins() { foreach (var pin in pins.ToList()) pin.Close(); }

        private void Choose(PinnedImage pin, CaptureAction action)
        {
            if (pending != pin) return;
            // 贴图保留可以再改的标注，取消直接丢弃，只有导出时才需要合成。
            var shot = action == CaptureAction.Pin || action == CaptureAction.Cancel ? null : pin.View.Rendered();
            var anchor = pin.PixelBounds;
            if (action == CaptureAction.AskAI)
            {
                // 图留着，方便对照着看回答。先让提问窗口拿到焦点再收起按钮条，焦点不会中途跑到别的软件那里。
                Ask(shot, anchor);
                EndPending();
                return;
            }
            // 先放进剪贴板再还焦点，用户马上按 Ctrl+V 也是新的。
            if (action == CaptureAction.Copy) Copy(shot);
            FrontWindow.Return(previous);
            EndPending();
            // 贴图就是留着不动。
            if (action != CaptureAction.Pin) pin.Close();
            if (action == CaptureAction.Copy) return;
            if (action == CaptureAction.Save) SaveToFile(shot);
            else if (action == CaptureAction.ExtractText) ExtractText(shot, anchor);
        }

        // MARK: 处理截下来的图

        /// 当场做完，一整块 4K 屏幕也不到 0.2 秒。放到后台的话，用户手快时会贴出上一次复制的东西。
        private static void Copy(Shot shot)
        {
            try
            {
                var png = Images.ToPng(shot.Image);
                Toast.Show(SystemClipboard.SetImage(shot.Image, png) ? "已复制到剪贴板" : "剪贴板被别的软件占着，没有复制成功。");
            }
            catch (Exception e) { Fail("复制", e); }
        }

        private async void SaveToFile(Shot shot)
        {
            var time = DateTime.Now;
            try
            {
                var path = await Task.Run(() => Write(shot, SaveDirectory, time));
                Toast.Show("已保存到 图片\\截图\\" + Path.GetFileName(path), 2.5);
            }
            catch (Exception e) { Fail("保存", e); }
        }

        /// 同一秒内存了两张时，后一张加上序号，不覆盖前一张。返回文件路径。
        public static string Write(Shot shot, string directory, DateTime time)
        {
            var data = shot.SmallestFile(out var extension);
            Directory.CreateDirectory(directory);
            var name = "截图 " + time.ToString("yyyy-MM-dd HH.mm.ss", System.Globalization.CultureInfo.InvariantCulture);
            for (int i = 1; ; i++)
            {
                var path = Path.Combine(directory, name + (i == 1 ? "" : "-" + i) + "." + extension);
                FileStream file;
                try { file = new FileStream(path, FileMode.CreateNew); }
                catch (IOException) when (File.Exists(path)) { continue; }
                using (file) file.Write(data, 0, data.Length);
                return path;
            }
        }

        /// 把图里的文字识别出来：放进剪贴板，并显示在一个小窗口里方便核对。
        private async void ExtractText(Shot shot, RECT anchor)
        {
            var back = previous;
            Toast.Show("正在识别文字…", 30);
            try
            {
                var text = await TextRecognizer.Recognize(shot);
                if (text.Length == 0)
                {
                    Toast.Show("这张图里没有识别到文字", 2.5);
                    return;
                }
                bool copied = SystemClipboard.SetText(text);
                Toast.Show(copied ? "已提取并复制到剪贴板" : "剪贴板被别的软件占着，没有复制成功。");
                // 识别期间用户又开始截下一张了，等他框完再弹，免得盖在选框上。
                while (overlay.IsActive) await Task.Delay(200);
                AIRunner.ShowText(copied ? "提取的文字（已复制）" : "提取的文字", text, anchor, back);
            }
            catch (Exception e) { Fail("提取文字", e); }
        }

        /// 先让用户看到要发的是哪张图、选好要问什么，再发给 AI。回答显示在图旁边的小窗口里。
        private void Ask(Shot shot, RECT anchor)
        {
            var back = previous;
            void CloseAsk() { ask?.Close(); ask = null; }
            bool sent = false;
            ask = new AskAIPanel(shot, async (title, prompt) =>
            {
                if (sent) return;
                sent = true;
                try
                {
                    var data = await Task.Run(() => shot.JpegForAI());
                    AIRunner.Run(title, new AIRequest { Prompt = prompt, Image = data, ImageType = "image/jpeg" }, anchor, previous: back);
                }
                catch (Exception e) { Fail("发送", e); }
                // 等回答窗口拿到焦点再收起。
                CloseAsk();
            }, () => { FrontWindow.Return(back); CloseAsk(); });
            ask.ShowBeside(anchor);
        }

        private static void Fail(string what, Exception e)
        {
            Log.Info(what + "截图内容失败：" + e);
            Toast.Show(what + "失败：" + e.Message, 4);
        }

        // MARK: 界面

        private void Reveal()
        {
            try
            {
                Directory.CreateDirectory(SaveDirectory);
                Process.Start(SaveDirectory);
            }
            catch (Exception e) { Fail("打开文件夹", e); }
        }

        /// 等菜单从屏幕上消失再抓屏，免得把它截进去。
        private async void StartFromMenu()
        {
            await Task.Delay(200);
            Start();
        }

        public IEnumerable<object> TrayItems() { yield return Ui.Item("截图", StartFromMenu); }

        public FrameworkElement CreatePage() => new LivePage(() => Ui.Page("截图", "按快捷键框选一块区域，然后选择：复制到剪贴板、贴在屏幕上，或保存成文件。",
            Ui.Button("现在截一张试试", Start, "Primary", Glyphs.Camera),
            Ui.Section(null, null,
                Ui.Line("截图快捷键", null, new ShortcutEditor("截图", combo, () => registration, SetCombo)),
                Ui.Line("保存位置", "图片\\截图（自动选 PNG 或 JPEG，哪个小用哪个）", Ui.Button("打开文件夹", Reveal, icon: Glyphs.Folder))),
            Ui.Tips("怎么用",
                "按下快捷键，画面就会定格。移动鼠标时，悬浮提示和菜单也会留在图里。点一下选中蓝框内的区域，滚动滚轮可扩大或缩小范围，也可以直接拖动框选。按 Esc 或点右键取消。",
                "松开鼠标后，截下的图留在原位不动，旁边出现一条按钮：复制、贴图、保存、取消。也可以直接按 C、T、S、Esc。",
                "按钮条上还可以：在图上画箭头、画方框、打码（之后复制、保存、贴图都带着标注），箭头和方框的颜色、粗细可以选，选过会记住；画好的方框和箭头，按住它的线可以拖动挪位置；提取图里的文字；把图发给 AI 提问。",
                "选贴图后，图就停在原位，浮在所有窗口上面：拖动可以移动，滚轮缩放，按住 Ctrl 滚轮调透明度，双击关闭（或先点一下再按 Esc）；右键可以复制、保存、画箭头、画方框、打码、换颜色和粗细。",
                "框选时鼠标旁边会显示所指位置的颜色值，按 C 复制它并退出。")), subscribe: a => { }, unsubscribe: a => { });
    }
}
