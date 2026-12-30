using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace Toolbox
{
    /// "问 AI"的小窗口：先让用户看到将要发出去的是哪张图，再选一条现成的指令，或者自己写一句问题。
    /// 只有用户在这里点了某条指令或"发送"，图才会发出去。
    public sealed class AskAIPanel : FloatingPanel
    {
        /// onSubmit 的两个参数是结果小窗口的标题、交给 AI 的要求。
        public AskAIPanel(Shot shot, Action<string, string> onSubmit, Action onCancel)
        {
            OnCancel = onCancel;
            Content = Build(shot, AISettings.Shared.Commands, AISettings.Shared.IsConfigured, onSubmit, onCancel);
            MouseLeftButtonDown += (s, e) => { if (e.ButtonState == MouseButtonState.Pressed) DragMove(); };
        }

        public void ShowBeside(RECT anchor)
        {
            var display = Displays.ForRect(anchor);
            ShowOn(display, (size, area) => Beside(anchor, size, area, (int)Math.Round(10 * display.Scale)));
        }

        public static FrameworkElement Build(Shot shot, IEnumerable<AICommand> commands, bool configured, Action<string, string> submit, Action cancel)
        {
            int w = shot.Image.PixelWidth, h = shot.Image.PixelHeight;
            // 缩略图最大 110×80，小图不放大。
            double scale = Math.Min(1 / shot.Scale, Math.Min(110.0 / w, 80.0 / h));
            var picture = new ImageBrush(shot.Image);
            RenderOptions.SetBitmapScalingMode(picture, BitmapScalingMode.HighQuality);
            var thumbnail = new Border { Width = Math.Max(1, w * scale), Height = Math.Max(1, h * scale), CornerRadius = new CornerRadius(4), BorderThickness = new Thickness(1), Background = picture, VerticalAlignment = VerticalAlignment.Top };
            thumbnail.SetResourceReference(Border.BorderBrushProperty, "Line");

            var top = new DockPanel();
            top.Children.Add(thumbnail);
            var about = Ui.Column(4, Ui.Text("这张图会发给 AI", 14, bold: true),
                Ui.Text($"{w} × {h} 像素。发送前会缩到长边不超过 1600 像素。图上的标注会一起发出去。", 12, "Dim"));
            about.Margin = new Thickness(12, 0, 0, 0);
            top.Children.Add(about);

            var chips = new WrapPanel { Margin = new Thickness(0, 0, -6, -6) };
            foreach (var c in commands)
            {
                var b = Ui.Button(c.Name, () => submit(c.Name, c.Prompt));
                b.Margin = new Thickness(0, 0, 6, 6);
                b.MaxWidth = 330;
                chips.Children.Add(b);
            }

            TextBox question = null;
            void Send()
            {
                var text = question.Text.Trim();
                if (text.Length > 0) submit("问 AI", text);
            }
            var send = Ui.Button("发送", Send);
            send.IsEnabled = false;
            question = Ui.Input("", "或者直接写一句问题，回车发送", t => send.IsEnabled = t.Trim().Length > 0);
            question.KeyDown += (s, e) => { if (e.Key == Key.Return) { e.Handled = true; Send(); } };
            question.Loaded += (s, e) => question.Focus();
            var ask = new DockPanel();
            DockPanel.SetDock(send, Dock.Right);
            send.Margin = new Thickness(6, 0, 0, 0);
            ask.Children.Add(send);
            ask.Children.Add(question);

            var close = Ui.Button("取消", cancel, tip: "Esc");
            close.HorizontalAlignment = HorizontalAlignment.Right;
            var root = Ui.Column(12, top,
                configured ? null : Ui.Status("还没有配置 AI 接口，请先到 Penknife 的“AI 助手”页填写。", "Warn"),
                chips.Children.Count > 0 ? chips : null, ask, close);
            root.Margin = new Thickness(14);
            root.Width = 360;
            return root;
        }
    }
}
