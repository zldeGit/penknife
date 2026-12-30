using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;

namespace Toolbox
{
    /// 判断一组快捷键能不能用、怎么改就不冲突。和界面分开，方便单独测试。
    public static class ShortcutRules
    {
        /// 和 next 会同时触发的已有快捷键；没有返回 null。siblings 是同一个动作的其他快捷键。
        public static KeyCombo Conflict(KeyCombo next, KeyCombo original, ShortcutBindings siblings, HotKeyCenter.Registration registration, HotKeyCenter center)
        {
            var other = siblings?.Values.FirstOrDefault(v => !v.Equals(original) && v.Overlaps(next));
            if (other != null) return other;
            // 原绑定当初没登记上时，同样的按键可能属于别的动作，不能把它排除掉。
            var registered = original != null && registration?.Failed.Contains(original) != true ? original : null;
            return center.Conflict(next, registered);
        }

        /// 换一种"仅左""仅右"的搭配后不冲突的写法，改动最少的优先；没有返回 null。
        public static KeyCombo FreeVariant(KeyCombo next, Func<KeyCombo, bool> isFree)
        {
            var options = new List<KeyCombo> { next };
            foreach (var m in next.ActiveModifiers)
            {
                foreach (var option in options.ToList())
                    foreach (var side in new[] { ModifierSide.Left, ModifierSide.Right }.Where(s => s != next.Side(m)))
                        options.Add(option.WithSide(side, m));
            }
            return options.Skip(1).OrderBy(o => next.ActiveModifiers.Count(m => o.Side(m) != next.Side(m))).FirstOrDefault(isFree);
        }
    }

    /// 设置快捷键的控件：点一下开始录制，可以给同一个动作加好几组，可以限定修饰键只认左边或右边。
    public sealed class ShortcutEditor : StackPanel
    {
        private ShortcutBindings bindings;
        private readonly Func<HotKeyCenter.Registration> registration;
        private readonly Action<ShortcutBindings> onChange;
        private readonly string purpose;
        private Popup sidePopup;

        public ShortcutEditor(string purpose, ShortcutBindings bindings, Func<HotKeyCenter.Registration> registration, Action<ShortcutBindings> onChange)
        {
            this.purpose = purpose;
            this.bindings = bindings;
            this.registration = registration;
            this.onChange = onChange;
            Orientation = Orientation.Horizontal;
            Unloaded += (s, e) => { if (IsRecording) ShortcutRecorder.Shared.Stop(); };
            Rebuild();
        }

        private object recordingKey;
        private bool IsRecording => ShortcutRecorder.Shared.Owner == this;

        private void Rebuild()
        {
            Children.Clear();
            var column = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            var values = (bindings?.Values ?? new KeyCombo[0]).ToList<KeyCombo>();
            bool adding = IsRecording && recordingKey == null;
            if (values.Count == 0 || adding) values.Add(null);
            foreach (var v in values)
            {
                var row = BuildRow(v);
                if (column.Children.Count > 0) ((FrameworkElement)row).Margin = new Thickness(0, 5, 0, 0);
                column.Children.Add(row);
            }
            Children.Add(column);
            if (bindings != null)
            {
                var add = Ui.Button(null, () => Toggle(null), "Flat", adding ? Glyphs.Remove : Glyphs.Add, adding ? "取消添加" : "保留已有的，再加一组快捷键");
                add.VerticalAlignment = VerticalAlignment.Bottom;
                add.Margin = new Thickness(4, 0, 0, 0);
                Children.Add(add);
            }
        }

        private UIElement BuildRow(KeyCombo value)
        {
            bool recording = IsRecording && Equals(recordingKey, value);
            var row = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };

            string problem = value == null ? null
                : registration()?.Failed.Contains(value) == true ? "已占用"
                : value.HasSideRestrictions && !HotKeyCenter.Shared.SideMonitorAvailable ? "未启用" : null;
            if (problem != null)
            {
                var warn = Ui.Row(4, Ui.Glyph(Glyphs.Warning, 13, "Warn"), Ui.Text(problem, 12, "Warn"));
                warn.Margin = new Thickness(0, 0, 8, 0);
                warn.ToolTip = problem == "已占用" ? "这组快捷键登记不上，多半被系统或别的软件占用了。其他几组不受影响。" : "区分左右修饰键的监听没有启动，请重新打开 Penknife。";
                row.Children.Add(warn);
            }

            var main = Ui.Button(recording ? "请按快捷键…" : value?.DisplayString ?? "录制快捷键", () => Toggle(value),
                tip: "点一下，再按想用的组合键。按 Esc 取消，按退格键清除。");
            System.Windows.Automation.AutomationProperties.SetName(main, purpose + "：" + (value?.DisplayString ?? "没有设置快捷键"));
            main.MinWidth = 140;
            if (recording) { main.SetResourceReference(Control.ForegroundProperty, "Accent"); main.SetResourceReference(Control.BorderBrushProperty, "Accent"); }
            else if (value == null) main.SetResourceReference(Control.ForegroundProperty, "Dim");
            row.Children.Add(main);

            if (value != null && !recording && value.ActiveModifiers.Any())
            {
                Button side = null;
                side = Ui.Button(null, () => OpenSides(side, value, value, null), "Flat", Glyphs.Down, "分别设置修饰键认左边、右边还是都行");
                side.Margin = new Thickness(2, 0, 0, 0);
                row.Children.Add(side);
            }
            if (value != null)
            {
                row.Children.Add(Ui.Button(null, () =>
                {
                    ShortcutRecorder.Shared.Stop();
                    Commit(bindings.Replacing(value, null));
                }, "Flat", Glyphs.Close, "只清除 " + value.DisplayString));
            }
            return row;
        }

        private void Toggle(KeyCombo original)
        {
            CloseSides();
            if (IsRecording && Equals(recordingKey, original))
            {
                ShortcutRecorder.Shared.Stop();
                return;
            }
            ShortcutRecorder.Shared.Stop();
            recordingKey = original;
            ShortcutRecorder.Shared.Start(this, (outcome, value) =>
            {
                Rebuild();
                if (outcome == ShortcutRecorder.Outcome.Clear && original != null) Commit(bindings.Replacing(original, null));
                if (outcome != ShortcutRecorder.Outcome.Set) return;
                // 重新录制时，仍在用的修饰键保留原来设的左右。
                if (original != null)
                    foreach (var m in value.ActiveModifiers.Where(m => (original.Modifiers & m) != 0)) value = value.WithSide(original.Side(m), m);
                Apply(value, original);
            });
            Rebuild();
        }

        private void Apply(KeyCombo next, KeyCombo original)
        {
            var center = HotKeyCenter.Shared;
            bool failedBefore = registration()?.Failed.Contains(next) == true;
            if (next.Equals(original) && !failedBefore) return;

            var occupied = ShortcutRules.Conflict(next, original, bindings, registration(), center);
            if (occupied != null)
            {
                var free = ShortcutRules.FreeVariant(next, o => ShortcutRules.Conflict(o, original, bindings, registration(), center) == null);
                if (free == null)
                {
                    Toast.Show($"{occupied.DisplayString} 已经用在别的动作上，请换一组。", 3);
                    return;
                }
                var hint = string.Join("，", next.ActiveModifiers.Where(m => free.Side(m) != next.Side(m)).Select(m => $"把 {KeyCombo.Title(m)} 设为「{KeyCombo.Title(free.Side(m))}」"));
                OpenSides(this, next, original, $"还没有保存。{occupied.DisplayString} 已经用在别的动作上，可以{hint}。");
                return;
            }
            if (!center.CanRegister(next, original))
            {
                // 小窗口里已经选中了新的那一项，和实际不符，关掉它。
                CloseSides();
                Toast.Show("这组快捷键已被系统或别的软件占用，保留原来的设置。", 3.5);
                return;
            }
            CloseSides();
            Commit(bindings?.Replacing(original, next) ?? ShortcutBindings.Of(new[] { next }));
        }

        private void Commit(ShortcutBindings value)
        {
            bindings = value;
            onChange(value);
            Rebuild();
        }

        // MARK: 左右修饰键

        private void CloseSides()
        {
            if (sidePopup != null) sidePopup.IsOpen = false;
            sidePopup = null;
        }

        private void OpenSides(UIElement target, KeyCombo draft, KeyCombo original, string warning)
        {
            CloseSides();
            ShortcutRecorder.Shared.Stop();
            var rows = new List<UIElement> { Ui.Row(8, Ui.Text("修饰键位置", bold: true), Ui.Text(draft.DisplayString, 13, "Dim")) };
            foreach (var m in draft.ActiveModifiers)
            {
                var g = new Grid { Width = 250 };
                g.Children.Add(Ui.Text(KeyCombo.Title(m)));
                var choices = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
                foreach (var side in new[] { ModifierSide.Any, ModifierSide.Left, ModifierSide.Right })
                {
                    var r = new RadioButton { Content = Ui.ButtonText(KeyCombo.Title(side)), IsChecked = draft.Side(m) == side, GroupName = "side" + m };
                    r.SetResourceReference(StyleProperty, "Segment");
                    r.Click += (s, e) => Apply(draft.WithSide(side, m), original);
                    choices.Children.Add(r);
                }
                g.Children.Add(choices);
                rows.Add(g);
            }
            if (warning != null)
            {
                var w = Ui.Text(warning, 12, "Warn");
                w.MaxWidth = 250;
                rows.Add(w);
            }
            var box = new Border { CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Padding = new Thickness(14), Child = Ui.Column(10, rows.ToArray()) };
            box.SetResourceReference(Border.BackgroundProperty, "Popup");
            box.SetResourceReference(Border.BorderBrushProperty, "Line");
            System.Windows.Documents.TextElement.SetFontFamily(box, Theme.Font);
            sidePopup = new Popup { Child = box, PlacementTarget = target, Placement = PlacementMode.Bottom, StaysOpen = false, AllowsTransparency = true, VerticalOffset = 4 };
            sidePopup.IsOpen = true;
        }
    }
}
