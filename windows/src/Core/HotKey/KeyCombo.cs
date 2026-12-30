using System;
using System.Collections.Generic;
using System.Linq;

namespace Toolbox
{
    /// 修饰键。数值和系统登记热键的接口一致。
    [Flags]
    public enum Mods { None = 0, Alt = 1, Ctrl = 2, Shift = 4, Win = 8 }

    public enum ModifierSide { Any, Left, Right }

    /// 一组快捷键：一个主键加若干修饰键，每个修饰键可以限定只认左边或右边那一个。
    public sealed class KeyCombo : IEquatable<KeyCombo>
    {
        /// 主键的系统编号（虚拟键码）。
        public readonly int Key;
        public readonly Mods Modifiers;
        /// 限定只认左边、右边的那些修饰键；两个都没有就是不限。
        public readonly Mods LeftOnly, RightOnly;

        public KeyCombo(int key, Mods modifiers, Mods leftOnly = Mods.None, Mods rightOnly = Mods.None)
        {
            Key = key;
            Modifiers = modifiers;
            LeftOnly = leftOnly & modifiers;
            RightOnly = rightOnly & modifiers & ~leftOnly;
        }

        /// 显示和设置界面里的排列顺序。
        public static readonly Mods[] AllModifiers = { Mods.Ctrl, Mods.Alt, Mods.Shift, Mods.Win };

        public static string Title(Mods m) => m.ToString();
        public static string Title(ModifierSide s) => s == ModifierSide.Left ? "仅左" : s == ModifierSide.Right ? "仅右" : "不限";

        public IEnumerable<Mods> ActiveModifiers => AllModifiers.Where(m => (Modifiers & m) != 0);
        public bool HasSideRestrictions => (LeftOnly | RightOnly) != 0;

        public ModifierSide Side(Mods m) =>
            (LeftOnly & m) != 0 ? ModifierSide.Left : (RightOnly & m) != 0 ? ModifierSide.Right : ModifierSide.Any;

        public KeyCombo WithSide(ModifierSide side, Mods m) => new KeyCombo(Key, Modifiers,
            side == ModifierSide.Left ? LeftOnly | m : LeftOnly & ~m,
            side == ModifierSide.Right ? RightOnly | m : RightOnly & ~m);

        /// 是否存在一种按法会同时触发两者。
        public bool Overlaps(KeyCombo o) => Key == o.Key && Modifiers == o.Modifiers
            && (LeftOnly & o.RightOnly) == 0 && (RightOnly & o.LeftOnly) == 0;

        /// left、right 是此刻左边、右边按着的修饰键。限定了单侧的修饰键两边同时按着时，不算命中。
        public bool Matches(Mods left, Mods right) => (left | right) == Modifiers
            && (LeftOnly & ~left) == 0 && (LeftOnly & right) == 0
            && (RightOnly & ~right) == 0 && (RightOnly & left) == 0;

        /// 能不能当快捷键：要带 Ctrl、Alt 或 Win；F1～F24、截屏键、暂停键可以单独用。
        public bool IsValid => (Modifiers & (Mods.Ctrl | Mods.Alt | Mods.Win)) != 0 || IsStandalone(Key);

        public static bool IsStandalone(int key) => (key >= 0x70 && key <= 0x87) || key == 0x2C || key == 0x13 || key == 0x91;

        public static bool IsModifier(int key) =>
            (key >= 0x10 && key <= 0x12) || (key >= 0xA0 && key <= 0xA5) || key == 0x5B || key == 0x5C;

        public string DisplayString
        {
            get
            {
                var parts = ActiveModifiers.Select(m =>
                    (Side(m) == ModifierSide.Left ? "左" : Side(m) == ModifierSide.Right ? "右" : "") + Title(m)).ToList();
                parts.Add(KeyName(Key));
                return string.Join(" + ", parts);
            }
        }

        public static string KeyName(int key)
        {
            if ((key >= 'A' && key <= 'Z') || (key >= '0' && key <= '9')) return ((char)key).ToString();
            if (key >= 0x70 && key <= 0x87) return "F" + (key - 0x6F);
            if (key >= 0x60 && key <= 0x69) return "小键盘 " + (key - 0x60);
            return names.TryGetValue(key, out var name) ? name : "键 " + key;
        }

        private static readonly Dictionary<int, string> names = new Dictionary<int, string>
        {
            [0x08] = "退格", [0x09] = "Tab", [0x0D] = "回车", [0x13] = "Pause", [0x14] = "大写锁定", [0x1B] = "Esc", [0x20] = "空格",
            [0x21] = "PgUp", [0x22] = "PgDn", [0x23] = "End", [0x24] = "Home", [0x25] = "←", [0x26] = "↑", [0x27] = "→", [0x28] = "↓",
            [0x2C] = "截屏键", [0x2D] = "Insert", [0x2E] = "Delete", [0x5D] = "菜单键",
            [0x6A] = "小键盘 *", [0x6B] = "小键盘 +", [0x6D] = "小键盘 -", [0x6E] = "小键盘 .", [0x6F] = "小键盘 /",
            [0x90] = "数字锁定", [0x91] = "滚动锁定",
            [0xAD] = "静音", [0xAE] = "音量减", [0xAF] = "音量加", [0xB0] = "下一首", [0xB1] = "上一首", [0xB2] = "停止播放", [0xB3] = "播放/暂停",
            [0xBA] = ";", [0xBB] = "=", [0xBC] = ",", [0xBD] = "-", [0xBE] = ".", [0xBF] = "/", [0xC0] = "`",
            [0xDB] = "[", [0xDC] = "\\", [0xDD] = "]", [0xDE] = "'",
        };

        public bool Equals(KeyCombo o) => o != null && Key == o.Key && Modifiers == o.Modifiers && LeftOnly == o.LeftOnly && RightOnly == o.RightOnly;
        public override bool Equals(object o) => Equals(o as KeyCombo);
        public override int GetHashCode() => Key | (int)Modifiers << 8 | (int)LeftOnly << 12 | (int)RightOnly << 16;
        public override string ToString() => DisplayString;

        // MARK: 存取

        public Dictionary<string, object> ToJson()
        {
            var d = new Dictionary<string, object> { ["key"] = Key, ["modifiers"] = Names(Modifiers) };
            if (LeftOnly != 0) d["left"] = Names(LeftOnly);
            if (RightOnly != 0) d["right"] = Names(RightOnly);
            return d;
        }

        public static KeyCombo FromJson(object o)
        {
            var d = o.Dict();
            int key = d.Int("key");
            return key <= 0 || key > 254 ? null : new KeyCombo(key, Parse(d.List("modifiers")), Parse(d.List("left")), Parse(d.List("right")));
        }

        private static List<object> Names(Mods m) => AllModifiers.Where(x => (m & x) != 0).Select(x => (object)x.ToString().ToLowerInvariant()).ToList();
        private static Mods Parse(List<object> names) => names.OfType<string>().Aggregate(Mods.None,
            (sum, n) => Enum.TryParse(n, true, out Mods m) ? sum | m : sum);
    }

    /// 同一个动作的全部快捷键。至少有一项；没有时整个对象为 null。
    public sealed class ShortcutBindings
    {
        public readonly IReadOnlyList<KeyCombo> Values;
        private ShortcutBindings(List<KeyCombo> values) { Values = values; }

        public static ShortcutBindings Of(IEnumerable<KeyCombo> combos)
        {
            var list = combos.Where(c => c != null).Distinct().ToList();
            return list.Count == 0 ? null : new ShortcutBindings(list);
        }

        public bool Contains(KeyCombo c) => Values.Contains(c);

        /// original 为空是追加；next 为空是删除；都有就是替换。
        public ShortcutBindings Replacing(KeyCombo original, KeyCombo next)
        {
            var list = Values.ToList();
            if (next != null && list.Contains(next)) return this;
            if (original == null)
            {
                if (next != null) list.Add(next);
                return Of(list);
            }
            int i = list.IndexOf(original);
            if (i < 0) return this;
            if (next != null) list[i] = next;
            else list.RemoveAt(i);
            return Of(list);
        }

        public object ToJson() => Values.Select(v => (object)v.ToJson()).ToList();
        public static ShortcutBindings FromJson(object o) => o is List<object> l ? Of(l.Select(KeyCombo.FromJson)) : null;
    }
}
