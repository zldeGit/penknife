using System;
using System.Collections.Generic;
using System.Linq;

namespace Toolbox
{
    /// 全局快捷键的登记处：不管当前在用哪个应用，按下登记过的组合键都会执行对应动作。
    ///
    /// 不限左右的组合向系统登记，平时没有任何开销。只有设置了"仅左""仅右"的组合才启动键盘监听，
    /// 清掉最后一条就停。全部方法只在界面线程上调用。
    public sealed class HotKeyCenter
    {
        public static readonly HotKeyCenter Shared = new HotKeyCenter();

        /// 一个动作的各组快捷键独立登记。一组冲突时，其他组仍然可用。
        public sealed class Registration
        {
            internal readonly Dictionary<KeyCombo, int> Ids = new Dictionary<KeyCombo, int>();
            public readonly HashSet<KeyCombo> Failed = new HashSet<KeyCombo>();
        }

        private sealed class Entry { public KeyCombo Combo; public Action Action; public bool InSystem; }

        private readonly Dictionary<int, Entry> entries = new Dictionary<int, Entry>();
        private int nextId = 1;
        private bool suspended;
        private SideKeyHook sideHook;

        /// 接收系统热键消息的窗口。启动时由外壳设置。
        public IntPtr Window;

        /// 左右限定快捷键的监听有没有在工作。
        public bool SideMonitorAvailable => sideHook != null;

        // MARK: 登记

        /// 只释放被删掉的绑定，保留的原样不动。
        public Registration Update(Registration previous, ShortcutBindings bindings, Action action)
        {
            var result = new Registration();
            if (previous != null)
            {
                foreach (var pair in previous.Ids)
                {
                    if (bindings != null && bindings.Contains(pair.Key))
                    {
                        result.Ids[pair.Key] = pair.Value;
                        entries[pair.Value].Action = action;
                    }
                    else Remove(pair.Value);
                }
            }
            if (bindings != null)
            {
                foreach (var combo in bindings.Values.Where(c => !result.Ids.ContainsKey(c)))
                {
                    int id = combo.IsValid ? Add(combo, action) : 0;
                    if (id != 0) result.Ids[combo] = id;
                    else result.Failed.Add(combo);
                }
            }
            UpdateSideHook();
            return bindings == null ? null : result;
        }

        public void Unregister(Registration registration)
        {
            if (registration == null) return;
            foreach (var id in registration.Ids.Values) Remove(id);
            registration.Ids.Clear();
            UpdateSideHook();
        }

        /// 临时登记几个不带修饰键的键，只在截图框选期间用。有一个登记不上就全部撤回，返回 null。
        public Registration RegisterPlainKeys(IEnumerable<KeyValuePair<int, Action>> keys)
        {
            if (suspended) return null;
            var result = new Registration();
            foreach (var pair in keys)
            {
                var combo = new KeyCombo(pair.Key, Mods.None);
                int id = Add(combo, pair.Value);
                if (id == 0)
                {
                    Unregister(result);
                    return null;
                }
                result.Ids[combo] = id;
            }
            return result;
        }

        private int Add(KeyCombo combo, Action action)
        {
            if (entries.Values.Any(e => e.Combo.Overlaps(combo))) return 0;
            int id = nextId++;
            var entry = new Entry { Combo = combo, Action = action };
            if (!combo.HasSideRestrictions)
            {
                if (!SystemRegister(id, combo)) return 0;
                entry.InSystem = true;
            }
            entries[id] = entry;
            return id;
        }

        private void Remove(int id)
        {
            if (!entries.TryGetValue(id, out var entry)) return;
            if (entry.InSystem) Native.UnregisterHotKey(Window, id);
            entries.Remove(id);
        }

        // 0x4000：按住不放时不重复触发。
        private bool SystemRegister(int id, KeyCombo c) =>
            Native.RegisterHotKey(Window, id, (uint)c.Modifiers | 0x4000, (uint)c.Key);

        // MARK: 冲突

        /// Penknife 自己已经登记的快捷键里，有没有会和它同时触发的。
        public KeyCombo Conflict(KeyCombo combo, KeyCombo excluding) =>
            entries.Values.Select(e => e.Combo).FirstOrDefault(c => !c.Equals(excluding) && c.Overlaps(combo));

        /// 试一下系统肯不肯让登记，试完马上释放。用来在改设置之前先发现"被别的软件占了"。
        public bool CanRegister(KeyCombo combo, KeyCombo replacing)
        {
            if (combo.HasSideRestrictions) return true;
            // 自己占着的（例如把"仅左"改回"不限"），不需要再试。
            if (entries.Values.Any(e => e.InSystem && e.Combo.Key == combo.Key && e.Combo.Modifiers == combo.Modifiers && e.Combo.Equals(replacing))) return true;
            const int probe = 0xBFFF;
            if (!SystemRegister(probe, combo)) return false;
            Native.UnregisterHotKey(Window, probe);
            return true;
        }

        // MARK: 触发

        public void Fire(int id)
        {
            if (suspended || !entries.TryGetValue(id, out var entry)) return;
            try { entry.Action(); }
            catch (Exception e) { Log.Info($"执行快捷键 {entry.Combo} 的动作时出错：{e}"); }
        }

        // MARK: 录制新快捷键期间暂停

        public void Suspend()
        {
            if (suspended) return;
            suspended = true;
            foreach (var pair in entries.Where(p => p.Value.InSystem)) Native.UnregisterHotKey(Window, pair.Key);
            sideHook?.Update(new Dictionary<int, KeyCombo>());
        }

        public void Resume()
        {
            if (!suspended) return;
            suspended = false;
            foreach (var pair in entries.Where(p => p.Value.InSystem))
                if (!SystemRegister(pair.Key, pair.Value.Combo)) Log.Info($"恢复快捷键 {pair.Value.Combo} 失败");
            UpdateSideHook();
        }

        private void UpdateSideHook()
        {
            var restricted = entries.Where(p => p.Value.Combo.HasSideRestrictions).ToDictionary(p => p.Key, p => p.Value.Combo);
            if (restricted.Count == 0)
            {
                sideHook?.Stop();
                sideHook = null;
                return;
            }
            if (sideHook == null)
            {
                var dispatcher = System.Windows.Threading.Dispatcher.CurrentDispatcher;
                try { sideHook = new SideKeyHook(id => dispatcher.BeginInvoke(new Action(() => Fire(id)))); }
                catch (Exception e)
                {
                    Log.Info("启动左右修饰键监听失败：" + e.Message);
                    return;
                }
            }
            sideHook.Update(suspended ? new Dictionary<int, KeyCombo>() : restricted);
        }

        /// 退出前全部释放。
        public void Shutdown()
        {
            foreach (var id in entries.Keys.ToList()) Remove(id);
            UpdateSideHook();
        }
    }
}
