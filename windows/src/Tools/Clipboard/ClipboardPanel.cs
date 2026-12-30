using System;
using System.ComponentModel;
using System.IO;
using System.Threading.Tasks;
using System.Windows.Input;

namespace Toolbox
{
    /// 按快捷键呼出的剪贴板历史列表窗口。第一次用时建好，之后只是藏起来，再打开就很快。
    public sealed class ClipboardPanel : FloatingPanel
    {
        private readonly ClipboardStore store;
        private readonly ClipboardList list;
        /// 打开列表之前用户正在用的窗口，粘贴回它那里。
        private IntPtr previous;
        private bool finished, pasting;

        public ClipboardPanel(ClipboardStore store)
        {
            this.store = store;
            Title = "剪贴板历史";
            Width = 540;
            Height = 460;
            list = new ClipboardList(store) { OnPaste = Paste, OnConvert = Convert, OnRunAI = RunAI };
            Content = list.Root;
            OnCancel = () => { if (list.IsMenuOpen) list.CloseMenu(); else CloseAndReturn(); };
            store.Changed += OnStoreChanged;
            // 用户点了别处，自动收起。
            Deactivated += (s, e) => Dismiss();
            // 一打开就能直接打字搜索。
            Activated += (s, e) => Keyboard.Focus(list.Search);
        }

        private void OnStoreChanged() { if (IsVisible) list.Refresh(); }

        /// 开着就收起，收着就打开。
        public void Toggle()
        {
            if (IsVisible) { CloseAndReturn(); return; }
            previous = Native.GetForegroundWindow();
            list.Reset();
            // 放在鼠标所在那块屏幕的中间偏上。
            ShowOn(Displays.AtCursor(), (size, area) =>
                Clamp(area.Left + (area.Width - size.cx) / 2, area.Top + (area.Height - size.cy) / 2 - area.Height / 10, size, area, 8));
            Keyboard.Focus(list.Search);
        }

        private void Dismiss()
        {
            if (!IsVisible) return;
            Hide();
            list.Release();
        }

        private void CloseAndReturn()
        {
            // 趁列表还在最前面时切回去。先藏起来的话，系统会自己挑一个窗口顶上，不一定是原来那个。
            FrontWindow.Return(previous);
            Dismiss();
        }

        protected override void OnClosing(CancelEventArgs e)
        {
            // Alt+F4 也只是收起。
            if (!finished) { e.Cancel = true; CloseAndReturn(); }
            base.OnClosing(e);
        }

        /// Penknife 退出时真正关掉。
        public void Finish()
        {
            finished = true;
            store.Changed -= OnStoreChanged;
            Close();
        }

        // MARK: 粘贴、转换和 AI

        private async void Paste(ClipboardItem item)
        {
            // 大图要读一小会儿，这期间再按一次回车不能粘贴两遍。
            if (pasting) return;
            pasting = true;
            string error;
            try { error = await Copy(item); }
            finally { pasting = false; }
            if (error != null) { Toast.Show(error, 2.5); return; }
            store.MoveToTop(item);
            CloseAndReturn();
            // 等原来的窗口重新接收按键。
            await Task.Delay(80);
            if (CanPasteInto(previous)) KeySender.PressCtrl('V');
            else Toast.Show("已放进剪贴板，按 Ctrl+V 粘贴", 2.5);
        }

        /// 从托盘菜单打开列表时，之前的窗口是任务栏或 Penknife 看不见的主窗口，没有地方可粘贴。
        private static bool CanPasteInto(IntPtr h) => h != IntPtr.Zero && Native.GetForegroundWindow() == h && h != Shell.Window
            && Native.IsWindowVisible(h) && !Native.ClassName(h).EndsWith("TrayWnd", StringComparison.Ordinal) && !FrontWindow.IsProtected(h);

        private const string Busy = "剪贴板正被别的软件占用，请再试一次";

        /// 把一条记录放进系统剪贴板。成功返回 null，否则返回要告诉用户的话。
        /// 这次变化是 Penknife 自己造成的，都声明不用再记。
        public static async Task<string> Copy(ClipboardItem item)
        {
            if (!item.IsImage) return SystemClipboard.SetText(item.Text, ignore: true) ? null : Busy;
            const string missing = "这张图片的文件找不到了";
            try
            {
                var path = ClipboardStore.PathOf(item);
                var png = await Task.Run(() => File.ReadAllBytes(path));
                var image = await Task.Run(() => Images.Decode(png));
                if (image == null) return missing;
                return SystemClipboard.SetImage(image, png, ignore: true) ? null : Busy;
            }
            catch (Exception e) when (e is IOException || e is UnauthorizedAccessException) { return missing; }
        }

        /// 用户点了某个转换按钮：结果放进剪贴板，作为新的一条排到最上面并选中，再按回车就能粘贴。
        private void Convert(DevConversion conversion)
        {
            var item = store.AddText(conversion.Result);
            bool copied = SystemClipboard.SetText(conversion.Result, ignore: true);
            list.Search.Text = "";
            list.Select(item);
            Toast.Show(copied ? "已转换，结果已放进剪贴板" : Busy);
        }

        /// 对一条文字记录执行一条 AI 指令。回答显示在列表原来的位置旁边。
        private void RunAI(AICommand command, ClipboardItem item)
        {
            // 先让回答窗口拿到焦点再收起列表，焦点不会中途跑到别的软件那里。
            AIRunner.Run(command.Name, new AIRequest { Prompt = command.Prompt, Text = item.Text }, PixelBounds, previous: previous);
            Dismiss();
        }
    }
}
