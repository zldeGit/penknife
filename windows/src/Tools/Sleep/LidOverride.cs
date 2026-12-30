using System;
using System.Collections.Generic;
using System.IO;

namespace Toolbox
{
    /// 临时把电源计划里"接通电源时，合上盖子"改成不采取任何操作，用完改回去。
    ///
    /// 这一项改了就一直留在系统里，程序退出也不会自动恢复。所以原值先存盘再改，
    /// 即使中途崩溃或断电，下次启动也知道该恢复成什么。
    public sealed class LidOverride
    {
        private const uint DoNothing = 0;

        private sealed class Original { public Guid Scheme; public uint Action; }

        private readonly IPowerSystem power;
        private readonly Func<bool> save;
        private Original original;
        private Guid? userChanged;

        /// save 把 ToJson 的内容写进设置文件，返回有没有写成。
        public LidOverride(IPowerSystem power, object saved, Func<bool> save)
        {
            this.power = power;
            this.save = save;
            var d = saved.Dict();
            if (Guid.TryParse(d.Str("scheme"), out var scheme) && d.Get("action") is double)
                original = new Original { Scheme = scheme, Action = (uint)d.Int("action") };
        }

        public object ToJson() => original == null ? null : new Dictionary<string, object> { ["scheme"] = original.Scheme.ToString(), ["action"] = original.Action };

        /// 改成"不采取任何操作"期间，用户自己又改成了别的。以用户的为准，不再去改。
        public bool UserChanged => userChanged != null;
        /// 用户点了重试，重新由 Penknife 接管。
        public void Retake() => userChanged = null;

        /// 可以反复调用，已经是要的状态时什么都不做。失败时抛异常。
        public void Set(bool on)
        {
            if (!on)
            {
                userChanged = null;
                Restore();
                return;
            }
            var scheme = power.ActiveScheme();
            if (original?.Scheme == scheme)
            {
                if (power.LidAction(scheme, true) == DoNothing) return;
                userChanged = scheme;
                Forget();
                return;
            }
            // 换了电源计划：先恢复原来那个，再改现在这个。
            Restore();
            if (userChanged == scheme) return;
            userChanged = null;
            // 本来就是"不采取任何操作"的不用改，也就不用恢复。
            if (!(power.LidAction(scheme, true) is uint action) || action == DoNothing) return;

            original = new Original { Scheme = scheme, Action = action };
            if (!save())
            {
                original = null;
                throw new IOException("原来的合盖动作没能存盘，没有改动系统设置。");
            }
            try
            {
                power.SetAcLidAction(scheme, DoNothing);
                power.Apply(scheme);
            }
            catch
            {
                try { Restore(); }
                catch (Exception e) { Log.Info("撤回合盖动作失败：" + e.Message); }
                throw;
            }
        }

        private void Restore()
        {
            if (original == null) return;
            var now = power.LidAction(original.Scheme, true);
            // 既不是我们改的值，也不是原值，说明用户自己改过；计划已经删掉的也不用管。
            if (now == DoNothing || now == original.Action)
            {
                if (now == DoNothing) power.SetAcLidAction(original.Scheme, original.Action);
                if (power.ActiveScheme() == original.Scheme) power.Apply(original.Scheme);
            }
            Forget();
        }

        private void Forget()
        {
            original = null;
            save();
        }
    }
}
