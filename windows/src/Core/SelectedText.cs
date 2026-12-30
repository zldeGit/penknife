using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using UIAutomationClient;

namespace Toolbox
{
    /// 取出用户在别的应用里选中的文字，以及把一段文字写回去替换掉选中的部分。
    public static class SelectedText
    {
        public sealed class Selection
        {
            public string Text;
            /// 选中的文字在屏幕上的位置。问不到时为 null。
            public RECT? Bounds;
        }

        private const int TextPatternId = 10014;

        /// 命令行窗口里 Ctrl+C 是"中断正在跑的程序"，不能替用户按。
        private static readonly HashSet<string> terminalClasses = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        { "ConsoleWindowClass", "CASCADIA_HOSTING_WINDOW_CLASS", "mintty", "PuTTY", "VirtualConsoleClass", "org.wezfurlong.wezterm" };
        private static readonly HashSet<string> terminalPrograms = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        { "WindowsTerminal", "conhost", "OpenConsole", "cmd", "powershell", "pwsh", "wezterm-gui", "alacritty", "kitty", "mintty", "putty", "MobaXterm", "Xshell", "SecureCRT", "FinalShell", "Tabby", "Hyper", "ghostty" };

        [DllImport("user32")] private static extern IntPtr GetClipboardOwner();

        /// 替用户按 Ctrl 加某个键。测试时换成别的，不真的按键。
        internal static Func<int, bool> Press = KeySender.PressCtrl;

        /// 不少 Windows 软件只认"回车加换行"，AI 给的只有换行，直接贴进去会挤成一行。
        public static string WindowsLines(string text) => PlainLines(text).Replace("\n", "\r\n");
        private static string PlainLines(string text) => text.Replace("\r\n", "\n").Replace('\r', '\n');

        public static bool IsTerminal(string windowClass, string program) =>
            terminalClasses.Contains(windowClass) || terminalPrograms.Contains(program);

        /// 没有选中时返回 null。先直接问当前应用"选中了什么"；它不回答时，替用户按一次复制，再把剪贴板恢复原样。
        public static async Task<Selection> Read()
        {
            // 编辑器里内嵌的命令行从窗口上看不出来，要看正在接收按键的那一小块是什么。
            bool terminal = false;
            var asked = await Uia.Run(a =>
            {
                var element = a.GetFocusedElement();
                if (element == null) return null;
                if ((element.CurrentClassName ?? "").IndexOf("xterm", StringComparison.OrdinalIgnoreCase) >= 0) System.Threading.Volatile.Write(ref terminal, true);
                return Ask(element);
            }, 600, null);
            if (asked != null)
            {
                asked.Text = PlainLines(asked.Text);
                return asked;
            }

            var front = Native.GetForegroundWindow();
            Native.GetWindowThreadProcessId(front, out uint pid);
            terminal |= IsTerminal(Native.ClassName(front), Path.GetFileNameWithoutExtension(Native.ProcessPath(pid)));
            var copied = await ReadViaCopy(terminal);
            return copied == null ? null : new Selection { Text = PlainLines(copied) };
        }

        private static Selection Ask(IUIAutomationElement element)
        {
            if (element.CurrentIsPassword != 0) return null;
            if (!(element.GetCurrentPattern(TextPatternId) is IUIAutomationTextPattern pattern)) return null;
            var ranges = pattern.GetSelection();
            if (ranges == null || ranges.Length == 0) return null;
            var range = ranges.GetElement(0);
            var text = range.GetText(-1);
            if (string.IsNullOrWhiteSpace(text)) return null;
            return new Selection { Text = text, Bounds = Union(range.GetBoundingRectangles()) };
        }

        /// 选中的文字跨几行就有几个矩形，每四个数是一个：左、上、宽、高。取能盖住它们的最小矩形。
        private static RECT? Union(Array numbers)
        {
            if (!(numbers is double[] v) || v.Length < 4) return null;
            double l = double.MaxValue, t = double.MaxValue, r = double.MinValue, b = double.MinValue;
            for (int i = 0; i + 3 < v.Length; i += 4)
            {
                l = Math.Min(l, v[i]); t = Math.Min(t, v[i + 1]);
                r = Math.Max(r, v[i] + v[i + 2]); b = Math.Max(b, v[i + 1] + v[i + 3]);
            }
            var rect = new RECT((int)l, (int)t, (int)r, (int)b);
            return rect.IsEmpty ? (RECT?)null : rect;
        }

        internal static async Task<string> ReadViaCopy(bool terminal)
        {
            SystemClipboard.BeginQuiet();
            try { return await Copy(terminal); }
            finally { SystemClipboard.EndQuiet(); }
        }

        // 读剪贴板时，内容可能要等对方软件现场生成（例如一大片表格），对方卡住就跟着等。所以都放到后台做。
        private static async Task<string> Copy(bool terminal)
        {
            if (!await KeySender.WaitReleased(1500)) return null;
            // 太大存不下时返回 null，之后就不恢复了。
            var saved = await Task.Run(SystemClipboard.Snapshot);
            uint before = Native.GetClipboardSequenceNumber();
            Press(terminal ? 0x2D : 'C');
            string copied = null;
            uint seen = before;
            // 等对方把内容放进剪贴板，最多 0.5 秒。有的软件先清空、过一会儿才放文字，所以没读到就接着等。
            for (int i = 0; i < 25 && copied == null; i++)
            {
                await Task.Delay(20);
                // 变一次只读一次：一直占着剪贴板，对方反而放不进来。
                uint sequence = Native.GetClipboardSequenceNumber();
                if (sequence == seen) continue;
                await Task.Run(() =>
                {
                    if (!SystemClipboard.Open(Shell.Window)) return;
                    try { copied = SystemClipboard.ReadText(); }
                    finally { Native.CloseClipboard(); }
                    seen = sequence;
                });
            }
            // 没变说明什么都没选中，不去动它。
            uint now = Native.GetClipboardSequenceNumber();
            if (now == before) return null;
            // 有的软件会分几次往里放，等它放完再恢复，否则恢复的内容又被盖掉。
            for (int i = 0; i < 10; i++)
            {
                await Task.Delay(60);
                uint last = now;
                now = Native.GetClipboardSequenceNumber();
                if (now == last) break;
            }
            await Task.Run(() => PutBack(saved));
            return string.IsNullOrWhiteSpace(copied) ? null : copied;
        }

        /// 恢复剪贴板。别的软件（剪贴板历史之类）常在内容刚变时抢着读，一次放不回去就再试，免得弄丢用户原来的内容。
        internal static void PutBack(List<KeyValuePair<uint, byte[]>> saved)
        {
            uint before = Native.GetClipboardSequenceNumber();
            for (int i = 0; i < 4 && saved != null && Native.GetClipboardSequenceNumber() == before; i++) SystemClipboard.Restore(saved);
        }

        /// 用一段文字替换掉当前选中的部分。调用前要保证原来的应用在接收按键。
        public static async Task Replace(string text)
        {
            SystemClipboard.BeginQuiet();
            try
            {
                var saved = await Task.Run(SystemClipboard.Snapshot);
                if (!SystemClipboard.SetText(WindowsLines(text), isTemporary: true))
                {
                    Toast.Show("剪贴板被别的软件占着，没有替换。请再试一次。", 3);
                    return;
                }
                Press('V');
                // 等对方贴完再恢复剪贴板。恢复早了，反应慢的软件贴进去的会是旧内容。
                await Task.Delay(600);
                // 这期间用户自己又复制了东西，就不要盖掉它。
                if (GetClipboardOwner() == Shell.Window) await Task.Run(() => PutBack(saved));
            }
            finally { SystemClipboard.EndQuiet(); }
        }
    }
}
