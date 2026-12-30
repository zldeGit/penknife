using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows.Threading;

namespace Toolbox
{
    /// 防止休眠。只在系统通知、规则变化和一次性定时器时工作，平时没有任何开销。
    /// Penknife 开着就有效，退出就恢复。界面在 SleepPage.cs。
    public sealed partial class SleepTool : ITool
    {
        private const string FileName = "sleep.json";

        private readonly IPowerSystem power;
        private readonly SleepPlan plan;
        private readonly LidOverride lid;
        private readonly DispatcherTimer deadline, retry, fallback;
        private IDisposable subscription;
        private SleepSensors sensors;
        private ShortcutBindings combo;
        private HotKeyCenter.Registration registration;
        private DateTime? lastClosure;
        /// 已经实际做到的状态，恢复失败时会和规则要求的不一样。
        private SleepActions done;
        private string failure, problem;
        private int retrySeconds = 2, armFailures;
        private bool disposed, retryByUser, closedWhileArmed;
        private DateTime releasedAt;

        /// 状态变了，页面要刷新。
        private event Action Changed;

        public string Id => "sleep";
        public string Title => "防止休眠";
        public string IconGlyph => Glyphs.Coffee;

        public SleepTool() : this(new PowerSystem()) { }

        public SleepTool(IPowerSystem power)
        {
            this.power = power;
            var saved = SettingsFile.Load(FileName).Dict();
            plan = SleepPlan.FromJson(saved);
            lid = new LidOverride(power, saved.Get("lidOriginal"), Save);
            lastClosure = SleepPlan.ParseTime(saved.Str("lastClosure"));
            combo = ShortcutBindings.FromJson(saved.Get("shortcut"));
            // 没有上盖的电脑只剩"开着"这一种情形；没有电池就谈不上拔电。
            if (!power.HasLid) plan.Scope = SleepScope.Open;
            if (!power.HasBattery && plan.Duration == SleepDuration.Connection) plan.Duration = SleepDuration.Always;
            sensors = new SleepSensors(power.HasBattery ? power.OnAc() : true, power.HasLid ? (bool?)null : false);

            deadline = Timer(() => Update());
            retry = Timer(() => Update(retryByUser, isRetry: true));
            fallback = Timer(SleepIfStillClosed);
            Shell.Message += OnMessage;
            Listen();
            RegisterShortcut();
            Update();
        }

        /// 登记后系统马上会把当前的供电和上盖状态发过来。
        private void Listen()
        {
            failure = null;
            try { subscription = subscription ?? power.Listen(Shell.Window); }
            catch (Exception e)
            {
                failure = "无法监听电源变化。" + e.Message;
                Log.Info(failure);
            }
        }

        private static DispatcherTimer Timer(Action action)
        {
            var t = new DispatcherTimer();
            t.Tick += (s, e) => { t.Stop(); action(); };
            return t;
        }

        private static void Start(DispatcherTimer t, TimeSpan after)
        {
            t.Stop();
            t.Interval = after < TimeSpan.FromMilliseconds(50) ? TimeSpan.FromMilliseconds(50) : after;
            t.Start();
        }

        public void Dispose()
        {
            if (disposed) return;
            disposed = true;
            Shell.Message -= OnMessage;
            foreach (var t in new[] { deadline, retry, fallback }) t.Stop();
            subscription?.Dispose();
            HotKeyCenter.Shared.Unregister(registration);
            // 临时任务随退出结束，下次启动不接着算。
            if (plan.StartedAt != null && plan.Duration != SleepDuration.Always) plan.Finished = true;
            foreach (var display in new[] { true, false })
                try { power.Hold(display, false); } catch (Exception e) { Log.Info("解除保持唤醒失败：" + e.Message); }
            for (int attempt = 1; attempt <= 3; attempt++)
            {
                try { lid.Set(false); break; }
                catch (Exception e) { Log.Info("恢复合盖动作失败：" + e.Message); }
            }
            Save();
        }

        private bool Save()
        {
            var d = plan.ToJson();
            d["lastClosure"] = SleepPlan.TimeText(lastClosure);
            d["lidOriginal"] = lid.ToJson();
            d["shortcut"] = combo?.ToJson();
            return SettingsFile.Save(FileName, d);
        }

        // MARK: 系统通知

        private void OnMessage(int message, IntPtr w, IntPtr l)
        {
            if (message != Native.WM_POWERBROADCAST) return;
            switch ((int)w)
            {
                case 0x8013:
                    // 内容依次是：16 字节编号、4 字节长度、数据。
                    var id = (Guid)Marshal.PtrToStructure(l, typeof(Guid));
                    int value = Marshal.ReadInt32(l, 16) >= 4 ? Marshal.ReadInt32(l, 20) : -1;
                    if (id == PowerEvents.Source) { if (power.HasBattery) sensors.Ac = value == 0 ? true : value > 0 ? false : (bool?)null; }
                    else if (id == PowerEvents.Lid) { if (power.HasLid) sensors.Closed = value == 0 ? true : value == 1 ? false : (bool?)null; }
                    else if (id != PowerEvents.Scheme && id != PowerEvents.LidAction) return;
                    Update();
                    break;
                case 0x7: case 0x12:
                    // 从休眠醒来：睡着时可能已经到期或拔了电。
                    if (power.HasBattery) sensors.Ac = power.OnAc();
                    Update();
                    break;
            }
        }

        // MARK: 按规则执行

        /// byUser 表示这次变化是用户在界面上或用快捷键改的。
        private void Update(bool byUser = false, bool isRetry = false)
        {
            if (disposed) return;
            var now = DateTime.UtcNow;
            if (plan.ShouldEnd(now, sensors.Ac))
            {
                plan.Finished = true;
                Save();
            }
            var actions = plan.Actions(sensors, now);
            bool enabled = plan.IsEnabled(now), wasArmed = done.ArmLid;
            problem = enabled && (sensors.Ac == null || sensors.Closed == null) ? "无法确认电源或上盖状态，暂时按系统设置休眠。" : null;

            deadline.Stop();
            if (enabled && plan.Deadline is DateTime end) Start(deadline, end - now);

            // 其中一项失败时，其余的照样做，免得拔电后恢复不全。
            Apply("控制屏幕常亮", () => { power.Hold(true, actions.KeepDisplay); done.KeepDisplay = actions.KeepDisplay; });
            Apply("控制空闲休眠", () => { power.Hold(false, actions.PreventIdle); done.PreventIdle = actions.PreventIdle; });
            if (power.HasLid) Apply("控制合盖休眠", () => { lid.Set(actions.ArmLid); done.ArmLid = actions.ArmLid; });
            if (lid.UserChanged) problem = "电源计划里的合盖动作被改成了别的，合盖时会按新的设置来。点“重试”可以重新由 Penknife 接管。";

            if (sensors.Closed == true && done.ArmLid)
            {
                if (!closedWhileArmed) { lastClosure = now; Save(); }
                closedWhileArmed = true;
            }
            else closedWhileArmed = false;

            // 合着盖子时失效（拔电或到期）：系统只在合盖那一刻判断要不要睡，之后不会再补，要由我们补上。
            // 用户亲手关掉的不补，他正在用着这台电脑。
            if (sensors.Closed != true || done.ArmLid) fallback.Stop();
            else if (wasArmed && !byUser)
            {
                releasedAt = now;
                Start(fallback, TimeSpan.FromSeconds(2));
            }

            // 没能接管或没能恢复的隔一会儿再试，间隔逐次加倍，最多 30 秒。
            retry.Stop();
            // 接管一直不成（例如在远程桌面里系统不让改）就不再试，页面上有提示和"重试"按钮；恢复则要一直试到成。
            if (byUser && !isRetry || done.ArmLid == actions.ArmLid) armFailures = 0;
            else if (actions.ArmLid) armFailures++;
            if (done.ArmLid != actions.ArmLid && armFailures <= 5 || done.PreventIdle && !actions.PreventIdle || done.KeepDisplay && !actions.KeepDisplay)
            {
                retryByUser = byUser;
                Start(retry, TimeSpan.FromSeconds(retrySeconds));
                retrySeconds = Math.Min(30, retrySeconds * 2);
            }
            else retrySeconds = 2;
            Changed?.Invoke();
        }

        private void Apply(string name, Action action)
        {
            try { action(); }
            catch (Exception e)
            {
                problem = name + "失败。" + e.Message;
                Log.Info(problem);
            }
        }

        private void SleepIfStillClosed()
        {
            // 定时器到得太晚，说明中间已经睡过一觉了。
            if (disposed || DateTime.UtcNow - releasedAt > TimeSpan.FromSeconds(7) || sensors.Closed != true || done.ArmLid) return;
            // 接着外接显示器时，用户可能正合着盖子在用。
            if (power.HasExternalDisplay() != false) return;
            try
            {
                if (!(power.LidAction(power.ActiveScheme(), sensors.Ac == true) is uint action) || action == 0) return;
            }
            catch (Exception e) { Log.Info("读取合盖动作失败：" + e.Message); return; }
            Log.Info("防休眠已失效而盖子还合着，让电脑睡眠");
            Task.Run(() =>
            {
                try { power.Sleep(); }
                catch (Exception e) { Log.Info("请求睡眠失败：" + e.Message); }
            });
        }

        // MARK: 用户的操作

        internal bool Enabled => plan.IsEnabled(DateTime.UtcNow);

        internal void SetEnabled(bool on, SleepDuration? duration = null)
        {
            if (duration != null) plan.Duration = duration.Value;
            if (on) plan.Start(DateTime.UtcNow);
            else plan.StartedAt = null;
            Commit();
        }

        internal void Change(Action<SleepPlan> edit)
        {
            bool wasOn = Enabled;
            var duration = plan.Duration;
            edit(plan);
            if (!wasOn) plan.StartedAt = null;
            else if (plan.Duration != duration) plan.Start(DateTime.UtcNow);
            Commit();
        }

        internal void Retry()
        {
            lid.Retake();
            Commit();
        }

        private void Commit()
        {
            Listen();
            if (!Save()) failure = "设置没能保存，重启 Penknife 后会丢失。";
            Update(byUser: true);
        }

        private void SetShortcut(ShortcutBindings value)
        {
            combo = value;
            Save();
            RegisterShortcut();
        }

        private void RegisterShortcut() => registration = HotKeyCenter.Shared.Update(registration, combo, () =>
        {
            SetEnabled(!Enabled);
            var name = power.HasBattery ? "接电防休眠" : "防休眠";
            Toast.Show(Warning ?? (Enabled ? "已开启" + name + (power.HasLid ? " · " + ScopeTitle(plan.Scope) : "") : "已关闭" + name));
        });
    }
}
