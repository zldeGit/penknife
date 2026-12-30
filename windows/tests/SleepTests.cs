using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Windows.Controls;

namespace Toolbox.Tests
{
    public static class SleepPolicyTests
    {
        private static readonly DateTime start = new DateTime(2026, 5, 1, 8, 0, 0, DateTimeKind.Utc);
        private static readonly SleepSensors open = new SleepSensors(true, false), closed = new SleepSensors(true, true);

        private static string Text(SleepActions a) => (a.ArmLid ? "合盖 " : "") + (a.PreventIdle ? "唤醒 " : "") + (a.KeepDisplay ? "屏幕" : "");

        public static void 各范围在开盖合盖时做什么()
        {
            var plan = new SleepPlan();
            Check.Equal("", Text(plan.Actions(open, start)) + Text(plan.Actions(closed, start)), "没开启");
            plan.Start(start);
            Check.Equal("合盖 ", Text(plan.Actions(open, start)), "仅合盖，开着盖时预先设好");
            Check.Equal("合盖 唤醒 ", Text(plan.Actions(closed, start)), "仅合盖，合上");
            plan.Scope = SleepScope.Both;
            plan.KeepScreenOn = true;
            Check.Equal("合盖 唤醒 屏幕", Text(plan.Actions(open, start)), "都有效，开盖");
            Check.Equal("合盖 唤醒 ", Text(plan.Actions(closed, start)), "都有效，合盖后不点亮屏幕");
            plan.Scope = SleepScope.Open;
            Check.Equal("唤醒 屏幕", Text(plan.Actions(open, start)), "仅开盖");
            Check.Equal("", Text(plan.Actions(closed, start)), "仅开盖，合上就不管了");
        }

        public static void 没接电或状态不明时什么都不做()
        {
            var plan = new SleepPlan();
            plan.Start(start);
            foreach (SleepScope scope in Enum.GetValues(typeof(SleepScope)))
                foreach (var s in new[] { new SleepSensors(false, true), new SleepSensors(false, false), new SleepSensors(null, true), new SleepSensors(null, false), new SleepSensors(true, null) })
                {
                    plan.Scope = scope;
                    Check.Equal("", Text(plan.Actions(s, start)), scope.ToString());
                }
        }

        public static void 临时任务到期和拔电()
        {
            foreach (SleepDuration duration in Enum.GetValues(typeof(SleepDuration)))
            {
                var plan = new SleepPlan { Duration = duration };
                plan.Start(start);
                Check.That(!plan.ShouldEnd(start, null), "供电不明时不结束");
                Check.Equal(duration != SleepDuration.Always, plan.ShouldEnd(start, false), duration + " 拔电");
                if (duration > 0)
                {
                    var end = start.AddMinutes((int)duration);
                    Check.Equal("合盖 唤醒 ", Text(plan.Actions(closed, end.AddSeconds(-1))), "到期前");
                    Check.That(Text(plan.Actions(closed, end)) == "" && plan.ShouldEnd(end, true), "到期");
                }
                else Check.That(plan.Deadline == null && plan.IsEnabled(start.AddDays(30)), "不限时");
                plan.Finished = true;
                Check.That(!plan.IsEnabled(start) && !plan.ShouldEnd(start, false), "结束后不再生效");
                plan.Start(start);
                Check.That(plan.IsEnabled(start), "可以再开");
            }
        }

        public static void 存取和坏数据()
        {
            var plan = new SleepPlan { Scope = SleepScope.Both, Duration = SleepDuration.TwoHours, KeepScreenOn = true, Finished = true, StartedAt = start.AddTicks(1234567) };
            var again = SleepPlan.FromJson(Json.Parse(Json.Write(plan.ToJson())).Dict());
            Check.That(again.Scope == plan.Scope && again.Duration == plan.Duration && again.KeepScreenOn && again.Finished && again.StartedAt == plan.StartedAt, "读回来一样");
            var bad = SleepPlan.FromJson(Json.Parse("{\"scope\":\"7\",\"duration\":45,\"startedAt\":\"昨天\"}").Dict());
            Check.That(bad.Scope == SleepScope.Closed && bad.Duration == SleepDuration.Always && bad.StartedAt == null, "看不懂的用默认值");
        }
    }

    public static class SleepToolTests
    {
        /// 假的电源：记下工具对它做过的事，不碰真实系统。
        private sealed class FakePower : IPowerSystem
        {
            public static readonly Guid A = Guid.NewGuid(), B = Guid.NewGuid();
            public bool HasLid { get; set; } = true;
            public bool HasBattery { get; set; } = true;
            public bool? Ac = true, External = false;
            public bool Idle, Display, FailWrite;
            public Guid Active = A;
            public int Applied, Slept;
            public readonly Dictionary<Guid, uint> OnAcLid = new Dictionary<Guid, uint> { [A] = 1, [B] = 2 };
            public uint OnBatteryLid = 1;

            public bool? OnAc() => Ac;
            public void Hold(bool display, bool on) { if (display) Display = on; else Idle = on; }
            public Guid ActiveScheme() => Active;
            public uint? LidAction(Guid s, bool ac) => !OnAcLid.TryGetValue(s, out var v) ? (uint?)null : ac ? v : OnBatteryLid;
            public void SetAcLidAction(Guid s, uint v)
            {
                if (FailWrite) throw new System.ComponentModel.Win32Exception(5);
                OnAcLid[s] = v;
            }
            public void Apply(Guid s) { Check.Equal(Active, s, "只能让正在用的计划生效"); Applied++; }
            public bool? HasExternalDisplay() => External;
            public void Sleep() => Slept++;
            public IDisposable Listen(IntPtr w) => null;

            public void Plug(bool on) { Ac = on; Send(PowerEvents.Source, on ? 0 : 1); }
            public void Close(bool on) => Send(PowerEvents.Lid, on ? 0 : 1);
            public void Switch(Guid s) { Active = s; Send(PowerEvents.Scheme, 0); }
        }

        private static void Send(Guid id, int value)
        {
            var p = Marshal.AllocHGlobal(24);
            Marshal.StructureToPtr(id, p, false);
            Marshal.WriteInt32(p, 16, 4);
            Marshal.WriteInt32(p, 20, value);
            Shell.RaiseMessage(Native.WM_POWERBROADCAST, new IntPtr(0x8013), p);
            Marshal.FreeHGlobal(p);
        }

        private static void Reset() => SettingsFile.Save("sleep.json", new Dictionary<string, object>());

        private static SleepTool Open(FakePower power, SleepScope scope = SleepScope.Closed, SleepDuration duration = SleepDuration.Always)
        {
            Reset();
            var tool = new SleepTool(power);
            tool.Change(p => { p.Scope = scope; p.Duration = duration; });
            power.Close(false);
            tool.SetEnabled(true);
            return tool;
        }

        private static object SavedLid => SettingsFile.Load("sleep.json").Dict().Get("lidOriginal");

        public static void 合盖动作改了再恢复()
        {
            var power = new FakePower();
            using (var tool = Open(power))
            {
                Check.Equal(0u, power.OnAcLid[FakePower.A], "已改");
                Check.That(SavedLid.Dict().Int("action") == 1 && SavedLid.Dict().Str("scheme") == FakePower.A.ToString(), "原值已存盘");
                Check.Equal("已接电 · 等待合盖", tool.Status);
                Check.That(!power.Idle, "开盖时不拦空闲休眠");
                power.Close(true);
                Check.That(power.Idle, "合盖后保持唤醒");
                power.Close(false);
                Check.That(!power.Idle, "开盖取消");
                int applied = power.Applied;
                power.Close(false);
                Check.Equal(applied, power.Applied, "状态没变就不重复写");
                power.Plug(false);
                Check.That(power.OnAcLid[FakePower.A] == 1 && SavedLid == null, "拔电恢复");
                Check.Equal("使用电池 · 等待接电", tool.Status);
                power.Plug(true);
                Check.Equal(0u, power.OnAcLid[FakePower.A], "接电再次生效");
                tool.SetEnabled(false);
                Check.That(power.OnAcLid[FakePower.A] == 1 && tool.Status == "跟随系统设置", "关闭恢复");
                tool.SetEnabled(true);
            }
            Check.That(power.OnAcLid[FakePower.A] == 1 && SavedLid == null, "退出恢复");
            using (new SleepTool(power))
            {
                power.Close(false);
                Check.Equal(0u, power.OnAcLid[FakePower.A], "一直有效的规则下次启动接着用");
            }
        }

        public static void 异常退出后恢复()
        {
            var power = new FakePower();
            power.OnAcLid[FakePower.A] = 0;
            var saved = "\"lidOriginal\":{\"scheme\":\"" + FakePower.A + "\",\"action\":3}}";
            SettingsFile.Save("sleep.json", Json.Parse("{" + saved));
            using (new SleepTool(power)) Check.That(power.OnAcLid[FakePower.A] == 3 && SavedLid == null, "启动时恢复原值");
            power.OnAcLid[FakePower.A] = 2;
            SettingsFile.Save("sleep.json", Json.Parse("{" + saved));
            using (new SleepTool(power)) Check.That(power.OnAcLid[FakePower.A] == 2 && SavedLid == null, "用户已经自己改过的不覆盖");
            power.OnAcLid.Remove(FakePower.A);
            SettingsFile.Save("sleep.json", Json.Parse("{" + saved));
            power.Active = FakePower.B;
            using (new SleepTool(power)) Check.That(SavedLid == null, "计划已经删掉");
        }

        public static void 用户中途改了合盖动作()
        {
            var power = new FakePower();
            using (var tool = Open(power))
            {
                power.OnAcLid[FakePower.A] = 2;
                Send(PowerEvents.LidAction, 2);
                Check.That(power.OnAcLid[FakePower.A] == 2 && tool.Warning != null, "以用户的为准并提示");
                power.Close(true);
                Check.Equal(2u, power.OnAcLid[FakePower.A], "后面的变化也不去改");
                tool.Retry();
                Check.That(power.OnAcLid[FakePower.A] == 0 && tool.Warning == null, "点重试重新接管");
                tool.SetEnabled(false);
                Check.Equal(2u, power.OnAcLid[FakePower.A], "恢复成用户新设的值");
            }
        }

        public static void 换电源计划()
        {
            var power = new FakePower();
            using (Open(power))
            {
                power.Switch(FakePower.B);
                Check.That(power.OnAcLid[FakePower.A] == 1 && power.OnAcLid[FakePower.B] == 0, "旧的恢复，新的接管");
            }
            Check.Equal(2u, power.OnAcLid[FakePower.B], "退出恢复新的");
        }

        public static void 改不了合盖动作时()
        {
            var power = new FakePower { FailWrite = true };
            using (var tool = Open(power, SleepScope.Both))
            {
                Check.That(tool.Warning != null && tool.Status == "控制未生效", "有提示");
                Check.That(power.Idle, "其余的照样生效");
                Check.That(power.OnAcLid[FakePower.A] == 1 && SavedLid == null, "没留下记录");
                power.FailWrite = false;
                tool.Retry();
                power.FailWrite = true;
                tool.SetEnabled(false);
                Check.Equal("正在恢复系统设置…", tool.Status);
                power.FailWrite = false;
                Check.That(Check.Pump(() => power.OnAcLid[FakePower.A] == 1, 4000), "恢复失败会自己重试");
                Check.Equal("跟随系统设置", tool.Status);
            }
        }

        public static void 合着盖子失效后补一次睡眠()
        {
            int Sleeps(Action<FakePower, SleepTool> act, SleepDuration duration = SleepDuration.Always, Action<FakePower> setUp = null)
            {
                var power = new FakePower();
                setUp?.Invoke(power);
                using (var tool = Open(power, duration: duration))
                {
                    power.Close(true);
                    act(power, tool);
                    Check.Pump(() => power.Slept > 0, 2300);
                    return power.Slept;
                }
            }
            Check.Equal(1, Sleeps((p, t) => p.Plug(false)), "拔电");
            Check.Equal(0, Sleeps((p, t) => { p.Plug(false); p.Plug(true); }), "马上又接上");
            Check.Equal(0, Sleeps((p, t) => { p.Plug(false); p.Close(false); }), "开盖了");
            Check.Equal(0, Sleeps((p, t) => p.Plug(false), setUp: p => p.OnBatteryLid = 0), "电池合盖动作本来就是无操作");
            Check.Equal(0, Sleeps((p, t) => p.Plug(false), setUp: p => p.External = true), "正用着外接显示器");
            Check.Equal(0, Sleeps((p, t) => t.SetEnabled(false)), "用户亲手关掉");
        }

        public static void 定时到期和不续期()
        {
            var power = new FakePower();
            Reset();
            var plan = new SleepPlan { Scope = SleepScope.Both, Duration = SleepDuration.HalfHour };
            plan.Start(DateTime.UtcNow.AddMinutes(-30).AddMilliseconds(400));
            SettingsFile.Save("sleep.json", plan.ToJson());
            using (var tool = new SleepTool(power))
            {
                power.Close(false);
                Check.That(power.Idle, "到期前有效");
                Check.That(Check.Pump(() => !power.Idle, 1500), "到期自动结束");
                Check.Equal("本次已结束", tool.Status);
                tool.SetEnabled(true, SleepDuration.Connection);
                Check.That(power.Idle, "重新开启");
                power.Plug(false);
                power.Plug(true);
                Check.That(!power.Idle && tool.Status == "本次已结束", "拔电即结束，再接电不续期");
                tool.SetEnabled(true, SleepDuration.Hour);
            }
            using (var tool = new SleepTool(power)) Check.Equal("本次已结束", tool.Status, "临时任务随退出结束");
        }

        public static void 台式机()
        {
            var power = new FakePower { HasLid = false, HasBattery = false, Ac = null };
            using (var tool = Open(power, SleepScope.Open, SleepDuration.Always))
            {
                Check.That(power.Idle && power.Applied == 0, "直接生效，不碰合盖动作");
                Check.Equal("保持唤醒", tool.Status);
                tool.Change(p => p.KeepScreenOn = true);
                Check.That(power.Display, "屏幕常亮");
                var menu = (MenuItem)tool.TrayItems().Single();
                var titles = menu.Items.OfType<MenuItem>().Select(Ui.TitleOf).ToList();
                Check.Equal("屏幕常亮|关闭防休眠|有效期|一直有效|30 分钟|1 小时|2 小时|4 小时|8 小时|防休眠设置…", string.Join("|", titles));
            }
            Check.That(!power.Idle && !power.Display, "退出释放");
        }

        public static void 设置页外观()
        {
            Reset();
            var pc = new SleepTool(new FakePower { HasLid = false, HasBattery = false });
            Check.Render(pc.CreatePage, "防休眠-台式机-关", 700, 460);
            pc.SetEnabled(true, SleepDuration.TwoHours);
            Check.Render(pc.CreatePage, "防休眠-台式机-开", 700, 500);
            pc.Dispose();

            var power = new FakePower();
            var laptop = Open(power, SleepScope.Both, SleepDuration.FourHours);
            power.Close(true);
            power.Close(false);
            Check.Render(laptop.CreatePage, "防休眠-笔记本", 700, 620);
            laptop.Change(p => p.Scope = SleepScope.Closed);
            power.OnAcLid[FakePower.A] = 3;
            Send(PowerEvents.LidAction, 3);
            Check.Render(laptop.CreatePage, "防休眠-笔记本-警告", 700, 620);
            laptop.Dispose();
            Reset();
        }
    }

    /// 只读真实电脑的状态，不改任何设置。
    public static class SleepSystemTests
    {
        [DllImport("powrprof")] private static extern uint PowerSettingAccessCheck(int kind, ref Guid setting);

        public static void 读取真实状态()
        {
            var power = new PowerSystem();
            var scheme = power.ActiveScheme();
            Harness.Print($"      上盖 {power.HasLid}，电池 {power.HasBattery}，接电 {power.OnAc()}，新式待机 {power.ModernStandby}，外接显示器 {power.HasExternalDisplay()?.ToString() ?? "不明"}");
            Harness.Print($"      合盖动作 接电 {power.LidAction(scheme, true)}，电池 {power.LidAction(scheme, false)}");
            var id = PowerEvents.LidAction;
            Harness.Print($"      有没有权限改合盖动作：{PowerSettingAccessCheck(0, ref id)}（0 是有）");
            Check.That(power.LidAction(scheme, true) <= 3, "合盖动作的值");
            Check.That(power.LidAction(Guid.NewGuid(), true) == null, "不存在的计划");
        }

        public static void 默认关闭时启动和退出()
        {
            SettingsFile.Save("sleep.json", new Dictionary<string, object>());
            var power = new PowerSystem();
            var before = power.LidAction(power.ActiveScheme(), true);
            using (var tool = new SleepTool()) Check.Equal("跟随系统设置", tool.Status);
            Check.Equal(before, power.LidAction(power.ActiveScheme(), true), "合盖动作没动过");
        }

        public static void 登记后收到当前状态()
        {
            var got = new Dictionary<Guid, int>();
            using (var w = new RawWindow(Native.WS_POPUP, Native.WS_EX_TOOLWINDOW, new RECT(), IntPtr.Zero, (m, wp, lp) =>
            {
                if (m != Native.WM_POWERBROADCAST || (int)wp != 0x8013) return null;
                got[(Guid)Marshal.PtrToStructure(lp, typeof(Guid))] = Marshal.ReadInt32(lp, 20);
                return new IntPtr(1);
            }))
            using (new PowerSystem().Listen(w.Handle))
            {
                Check.Pump(() => got.Count == 4, 1500);
                string Value(Guid g) => got.TryGetValue(g, out var v) ? v.ToString() : "没收到";
                Harness.Print($"      供电 {Value(PowerEvents.Source)}，上盖 {Value(PowerEvents.Lid)}，计划 {Value(PowerEvents.Scheme)}，合盖动作 {Value(PowerEvents.LidAction)}");
                Check.That(got.ContainsKey(PowerEvents.Source), "收到供电状态");
            }
        }

        public static void 申请和释放保持唤醒()
        {
            var power = new PowerSystem();
            // 没有桌面的系统会话里不支持屏幕常亮，只测防休眠。
            bool desktop = Process.GetCurrentProcess().SessionId != 0;
            power.Hold(false, true);
            if (desktop) power.Hold(true, true);
            var during = Requests();
            power.Hold(false, false);
            power.Hold(true, false);
            var after = Requests();
            // 普通权限下这条命令只会报错，核对不了。
            if (!during.Contains("DISPLAY")) { Harness.Print("      没有管理员权限，没有核对"); return; }
            var own = Path.GetFileName(typeof(SleepSystemTests).Assembly.Location);
            Check.Equal(desktop ? 2 : 1, during.Split(new[] { own }, StringSplitOptions.None).Length - 1, "列表里有我们的申请");
            Check.That(!after.Contains(own), "已释放");
        }

        private static string Requests()
        {
            using (var p = Process.Start(new ProcessStartInfo("powercfg", "/requests") { UseShellExecute = false, RedirectStandardOutput = true, CreateNoWindow = true }))
                return p.StandardOutput.ReadToEnd();
        }
    }
}
