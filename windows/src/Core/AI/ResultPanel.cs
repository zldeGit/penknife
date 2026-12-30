using System;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace Toolbox
{
    /// 小窗口里的内容。和窗口分开，不弹窗也能单独画出来检查。
    public sealed class ResultView : DockPanel
    {
        private readonly ContentControl body = new ContentControl { Focusable = false }, footer = new ContentControl { Focusable = false };

        /// 用户点了"替换原文"，参数是要写回去的文字。
        public Action<string> OnReplace;

        public ResultView(string title, Action onClose, Action onDrag)
        {
            var close = Ui.Button(null, onClose, "Flat", Glyphs.Close, "关闭（Esc）");
            var head = new DockPanel { Background = System.Windows.Media.Brushes.Transparent, Cursor = Cursors.SizeAll };
            SetDock(close, Dock.Right);
            close.Cursor = Cursors.Arrow;
            close.Margin = new Thickness(0, 0, 4, 0);
            close.VerticalAlignment = VerticalAlignment.Center;
            head.Children.Add(close);
            var name = Ui.Text(title, 14, bold: true);
            name.Margin = new Thickness(14, 9, 0, 9);
            name.TextWrapping = TextWrapping.NoWrap;
            name.TextTrimming = TextTrimming.CharacterEllipsis;
            head.Children.Add(name);
            head.MouseLeftButtonDown += (s, e) => { if (e.ButtonState == MouseButtonState.Pressed) onDrag(); };

            var line = new Border { Height = 1 };
            line.SetResourceReference(Border.BackgroundProperty, "Line");
            foreach (var e in new UIElement[] { head, line }) { SetDock(e, Dock.Top); Children.Add(e); }
            SetDock(footer, Dock.Bottom);
            Children.Add(footer);
            Children.Add(body);

            var t = Ui.Text("正在等 AI 回答…", 13, "Dim");
            t.Margin = new Thickness(14, 12, 14, 12);
            t.VerticalAlignment = VerticalAlignment.Top;
            body.Content = t;
        }

        public void ShowError(string message)
        {
            body.Content = Scrollable(message, "Bad");
            footer.Content = null;
        }

        public void ShowText(string text, string note, bool canReplace)
        {
            body.Content = Scrollable(text, "Text");
            var buttons = Ui.Row(8,
                Ui.Button("复制", () => Toast.Show(SystemClipboard.SetText(SelectedText.WindowsLines(text)) ? "已复制" : "剪贴板被别的软件占着，请再试一次。"), icon: Glyphs.Copy),
                canReplace ? Ui.Button("替换原文", () => OnReplace?.Invoke(text), icon: Glyphs.Undo) : null);
            footer.Content = new Border { Padding = new Thickness(14, 8, 14, 10), Child = Ui.Column(8, note == null ? null : Ui.Selectable(note, "Warn"), buttons) };
        }

        private static UIElement Scrollable(string text, string color)
        {
            var t = Ui.Selectable(text, color);
            t.Padding = new Thickness(14, 10, 10, 10);
            t.FontSize = 13.5;
            t.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
            return t;
        }
    }

    /// 显示一段结果的小窗口：AI 的回答、译文、从图里提取出来的文字都用它。
    /// 可以拖动、可以同时开好几个，关掉之前一直留在屏幕上。
    public sealed class ResultPanel : FloatingPanel
    {
        private readonly ResultView view;
        private readonly CancellationTokenSource cancel = new CancellationTokenSource();
        /// 出现之前用户正在用的窗口。关掉时还给它，"替换原文"也是贴回它那里。
        private readonly IntPtr previous;
        private bool closed;

        /// 用户点了"替换原文"。小窗口此时已经关掉，参数是要写回去的文字。
        public Action<string> OnReplace;
        public CancellationToken Token => cancel.Token;
        public IntPtr Previous => previous;

        /// anchor：贴着它放（屏幕坐标）；不传就放在鼠标旁边。
        public ResultPanel(string title, RECT? anchor, IntPtr previous = default)
        {
            this.previous = previous != IntPtr.Zero ? previous : Native.GetForegroundWindow();
            Width = 420;
            Height = 290;
            OnCancel = CloseAndReturn;
            view = new ResultView(title, CloseAndReturn, DragMove) { OnReplace = text => { CloseAndReturn(); OnReplace?.Invoke(text); } };
            Content = view;

            var near = anchor ?? CursorAnchor();
            ShowOn(Displays.ForRect(near), (size, area) => Beside(near, size, area, 10));
        }

        public void ShowError(string message)
        {
            if (!closed) view.ShowError(message);
        }

        public void ShowText(string text, string note = null, bool canReplace = false)
        {
            if (!closed) view.ShowText(text, note, canReplace);
        }

        private void CloseAndReturn()
        {
            FrontWindow.Return(previous);
            Close();
        }

        protected override void OnClosed(EventArgs e)
        {
            closed = true;
            cancel.Cancel();
            base.OnClosed(e);
        }
    }

    /// 调用 AI 并把回答显示在小窗口里。各个工具要用 AI 时都走这里。
    public static class AIRunner
    {
        public static ResultPanel Run(string title, AIRequest request, RECT? near, bool allowReplace = false, IntPtr previous = default)
        {
            var panel = new ResultPanel(title, near, previous);
            var settings = AISettings.Shared;
            var key = settings.Key();
            if (!settings.IsConfigured || key == null)
            {
                panel.ShowError(AIException.NotConfigured);
                return panel;
            }
            panel.OnReplace = async text =>
            {
                // 等原来的窗口重新接收按键。
                await Task.Delay(120);
                if (panel.Previous != IntPtr.Zero && (Native.GetForegroundWindow() == panel.Previous || FrontWindow.Activate(panel.Previous)))
                {
                    await SelectedText.Replace(text);
                    return;
                }
                // 小窗口已经关了，不留一份的话这段回答就找不回来了。
                bool gone = !Native.IsWindow(panel.Previous), copied = SystemClipboard.SetText(SelectedText.WindowsLines(text));
                Toast.Show((gone ? "原来的窗口已经不在了" : "切不回原来的窗口") + "，没有替换。" + (copied ? "回答已复制到剪贴板。" : ""), 4);
            };
            Ask(panel, request, settings, key, allowReplace);
            return panel;
        }

        private static async void Ask(ResultPanel panel, AIRequest request, AISettings settings, string key, bool allowReplace)
        {
            try
            {
                var response = await AIClient.Complete(request, settings.BaseUrl, settings.Model, key, settings.Effort, panel.Token);
                panel.ShowText(response.Text, response.Note, allowReplace);
            }
            catch (OperationCanceledException) { /* 用户关掉了小窗口 */ }
            catch (Exception e) { panel.ShowError(e.Message); }
        }

        /// 不调用 AI，直接显示一段现成的文字。
        public static ResultPanel ShowText(string title, string text, RECT? near, IntPtr previous = default)
        {
            var panel = new ResultPanel(title, near, previous);
            panel.ShowText(text);
            return panel;
        }
    }
}
