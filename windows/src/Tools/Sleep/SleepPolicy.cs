using System;
using System.Collections.Generic;
using System.Globalization;

namespace Toolbox
{
    public enum SleepScope { Closed, Both, Open }

    /// 正数是分钟数。Always 是每次接电都生效，Connection 是到这次拔电为止。
    public enum SleepDuration { Always = 0, Connection = -1, HalfHour = 30, Hour = 60, TwoHours = 120, FourHours = 240, EightHours = 480 }

    /// 当前的供电和上盖。空表示不知道，这时不能替用户决定。
    public struct SleepSensors
    {
        public bool? Ac, Closed;
        public SleepSensors(bool? ac, bool? closed) { Ac = ac; Closed = closed; }
    }

    public struct SleepActions
    {
        /// 让合盖不触发休眠。
        public bool ArmLid;
        public bool PreventIdle, KeepDisplay;
    }

    /// 用户设的规则，以及由它算出此刻该做什么。只做计算，不碰系统。
    public sealed class SleepPlan
    {
        public SleepScope Scope = SleepScope.Closed;
        public SleepDuration Duration = SleepDuration.Always;
        public bool KeepScreenOn;
        /// 空表示已关闭。只在重新开启、重新计时或更换时长时更新。
        public DateTime? StartedAt;
        /// StartedAt 那一次已经结束。重新接电不会悄悄续期，要用户再开。
        public bool Finished;

        public DateTime? Deadline => Duration > 0 ? StartedAt?.AddMinutes((int)Duration) : null;

        public bool IsEnabled(DateTime now) => StartedAt != null && !Finished && !(Deadline <= now);

        /// 临时任务到期或拔电即结束。
        public bool ShouldEnd(DateTime now, bool? ac) =>
            StartedAt != null && !Finished && (Duration != SleepDuration.Always && ac == false || Deadline <= now);

        public SleepActions Actions(SleepSensors sensors, DateTime now)
        {
            if (!IsEnabled(now) || sensors.Ac != true || !(sensors.Closed is bool closed)) return new SleepActions();
            bool active = closed ? Scope != SleepScope.Open : Scope != SleepScope.Closed;
            return new SleepActions
            {
                // 合盖那一刻系统就按电源计划办了，来不及再改，所以接着电就要预先设好。
                ArmLid = Scope != SleepScope.Open,
                PreventIdle = active,
                KeepDisplay = active && !closed && KeepScreenOn,
            };
        }

        public void Start(DateTime now) { StartedAt = now; Finished = false; }

        public Dictionary<string, object> ToJson() => new Dictionary<string, object>
        {
            ["scope"] = Scope.ToString().ToLowerInvariant(),
            ["duration"] = (int)Duration,
            ["keepScreenOn"] = KeepScreenOn,
            ["startedAt"] = TimeText(StartedAt),
            ["finished"] = Finished,
        };

        public static SleepPlan FromJson(Dictionary<string, object> d)
        {
            var plan = new SleepPlan { KeepScreenOn = d.Bool("keepScreenOn"), StartedAt = ParseTime(d.Str("startedAt")), Finished = d.Bool("finished") };
            if (Enum.TryParse(d.Str("scope"), true, out SleepScope scope) && Enum.IsDefined(typeof(SleepScope), scope)) plan.Scope = scope;
            var duration = (SleepDuration)d.Int("duration");
            if (Enum.IsDefined(typeof(SleepDuration), duration)) plan.Duration = duration;
            return plan;
        }

        public static string TimeText(DateTime? t) => t?.ToString("o", CultureInfo.InvariantCulture);
        public static DateTime? ParseTime(string s) =>
            DateTime.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out var t) ? t.ToUniversalTime() : (DateTime?)null;
    }
}
