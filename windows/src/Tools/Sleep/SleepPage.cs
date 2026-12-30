using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;

namespace Toolbox
{
    /// 防休眠的设置页和托盘菜单。没有上盖、没有电池的台式机上，相应的选项和说法都去掉。
    public sealed partial class SleepTool
    {
        private static string ScopeTitle(SleepScope s) => s == SleepScope.Closed ? "仅合盖" : s == SleepScope.Both ? "开盖和合盖" : "仅开盖";

        private string DurationTitle(SleepDuration d)
        {
            switch (d)
            {
                case SleepDuration.Always: return power.HasBattery ? "每次接电" : "一直有效";
                case SleepDuration.Connection: return "直到拔电";
                case SleepDuration.HalfHour: return "30 分钟";
                default: return (int)d / 60 + " 小时";
            }
        }

        private IEnumerable<SleepDuration> Durations => new[]
        {
            SleepDuration.Always, SleepDuration.Connection, SleepDuration.HalfHour, SleepDuration.Hour,
            SleepDuration.TwoHours, SleepDuration.FourHours, SleepDuration.EightHours,
        }.Where(d => power.HasBattery || d != SleepDuration.Connection);

        internal string Status
        {
            get
            {
                if (failure != null) return "设置需要检查";
                if (!Enabled)
                {
                    if (done.ArmLid || done.PreventIdle || done.KeepDisplay) return "正在恢复系统设置…";
                    return plan.StartedAt == null ? "跟随系统设置" : "本次已结束";
                }
                if (problem != null) return "控制未生效";
                if (sensors.Ac == false) return "使用电池 · 等待接电";
                return (power.HasBattery ? "已接电 · " : "") + (done.PreventIdle ? done.KeepDisplay ? "屏幕常亮" : "保持唤醒" : done.ArmLid ? "等待合盖" : "等待开盖");
            }
        }

        internal string Warning => failure ?? problem;

        // MARK: 托盘菜单

        public IEnumerable<object> TrayItems()
        {
            var end = Enabled ? plan.Deadline?.ToLocalTime().ToString("HH:mm") : null;
            var menu = new MenuItem { Header = Title };
            menu.Items.Add(Ui.Item(Status + (end == null ? "" : " · " + end + " 结束"), null, enabled: false));
            menu.Items.Add(new Separator());
            menu.Items.Add(Ui.Item(Enabled ? "关闭防休眠" : "开启防休眠", () => SetEnabled(!Enabled)));
            menu.Items.Add(new Separator());
            menu.Items.Add(Ui.Item(power.HasLid ? "接电时 · " + ScopeTitle(plan.Scope) : "有效期", null, enabled: false));
            foreach (var d in Durations)
                menu.Items.Add(Ui.Item(DurationTitle(d), () => SetEnabled(true, d), Enabled && plan.Duration == d));
            menu.Items.Add(new Separator());
            menu.Items.Add(Ui.Item("防休眠设置…", () => Shell.OpenPage(Id)));
            return new object[] { menu };
        }

        // MARK: 设置页

        public FrameworkElement CreatePage() => new LivePage(BuildPage, h => Changed += h, h => Changed -= h);

        private UIElement BuildPage()
        {
            bool lidded = power.HasLid, battery = power.HasBattery;
            var color = Warning != null ? "Warn" : done.PreventIdle ? "Good" : Enabled ? "Accent" : "Dim";
            UIElement scope = null, screen = null, end = null, last = null, warning = null;
            if (Warning != null)
                warning = Ui.Section(null, null, Ui.Line(Warning, null, Ui.Button("重试", Retry), Ui.Glyph(Glyphs.Warning, 16, "Warn")));
            if (lidded)
            {
                scope = Ui.Line("保持唤醒", null, Ui.Row(2, new[] { SleepScope.Closed, SleepScope.Both, SleepScope.Open }.Select(s =>
                {
                    // 直接给文字的话，选中后文字不会跟着变成强调色上的颜色，要自己绑定。
                    var label = new TextBlock { Text = ScopeTitle(s) };
                    var b = new RadioButton { Content = label, IsChecked = plan.Scope == s };
                    label.SetBinding(TextBlock.ForegroundProperty, new System.Windows.Data.Binding("Foreground") { Source = b });
                    System.Windows.Automation.AutomationProperties.SetName(b, label.Text);
                    b.SetResourceReference(FrameworkElement.StyleProperty, "Segment");
                    b.Click += (o, e) => Change(p => p.Scope = s);
                    return (UIElement)b;
                }).ToArray()));
                if (lastClosure is DateTime t) last = Ui.Line(battery ? "上次接电合盖" : "上次合盖", null, Ui.Text(TimeText(t), color: "Dim"));
            }
            if (plan.Scope != SleepScope.Closed)
            {
                var name = lidded ? "开盖时让屏幕常亮" : "让屏幕常亮";
                screen = Ui.Line(name, null, Ui.Switch(plan.KeepScreenOn, on => Change(p => p.KeepScreenOn = on), name));
            }
            if (Enabled && plan.Deadline is DateTime d)
                end = Ui.Line("结束时间", null, Ui.Row(10, Ui.Text(TimeText(d), color: "Dim"), Ui.Button("重新计时", () => SetEnabled(true))));

            return Ui.Page(Title, battery ? "接着电源时让电脑一直运行，不自动休眠。" : "开启后电脑不会因为空闲而自动休眠。", null,
                Ui.Section(null, null, Ui.Line(Status, null, Ui.Switch(Enabled, on => SetEnabled(on), battery ? "接电防休眠" : "防休眠"), Ui.Glyph(Glyphs.Coffee, 18, color))),
                warning,
                Ui.Section(battery ? "接电时" : "开启后", ScopeNote + DurationNote, scope, screen,
                    Ui.Line("有效期", null, Ui.Choice(Durations.Select(v => new KeyValuePair<SleepDuration, string>(v, DurationTitle(v))), plan.Duration, v => Change(p => p.Duration = v))),
                    end),
                Ui.Section(null, "规则在 Penknife 运行期间有效，退出 Penknife 就恢复系统设置。" + (plan.Scope == SleepScope.Open ? ""
                        : "合盖不休眠是靠临时修改电源计划里的合盖动作实现的，关闭、到期、拔电或退出时会自动改回。合盖运行时请保持通风。"),
                    Ui.Line("开关快捷键", null, new ShortcutEditor("防休眠开关", combo, () => registration, SetShortcut)), last));
        }

        private static string TimeText(DateTime t) => t.ToLocalTime().ToString("M月d日 HH:mm");

        private string ScopeNote
        {
            get
            {
                if (!power.HasLid) return "只阻止空闲后的自动休眠，手动让电脑睡眠不受影响。";
                switch (plan.Scope)
                {
                    case SleepScope.Closed: return "合盖后任务继续运行。开盖时按系统设置休眠。";
                    case SleepScope.Both: return "开盖和合盖都能持续运行。";
                    default: return "开盖时任务持续运行，合盖后按系统设置休眠。";
                }
            }
        }

        private string DurationNote
        {
            get
            {
                if (!power.HasBattery) return plan.Duration == SleepDuration.Always ? "" : "从开启时计时，到期自动关闭。";
                switch (plan.Duration)
                {
                    case SleepDuration.Always: return "拔电后恢复正常睡眠，下次接电自动生效。";
                    case SleepDuration.Connection: return "本次拔电后自动关闭，下次需手动开启。";
                    default: return "从开启时计时，到期或拔电即结束。";
                }
            }
        }
    }
}
