using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Threading.Tasks;
using UIAutomationClient;

namespace Toolbox
{
    /// 一个窗口里各级控件的边界。画面已经定格，所以问过一次就记住，鼠标在同一片区域里移动时不用再问。
    public sealed class ElementTree
    {
        private sealed class Node
        {
            public RECT Rect;
            public IUIAutomationElement Element;
            public List<Node> Children;
        }

        private readonly IntPtr window;
        private readonly RECT windowRect;
        private Node root;
        private bool failed;

        public ElementTree(IntPtr window, RECT windowRect)
        {
            this.window = window;
            this.windowRect = windowRect;
        }

        /// 包住这一点的各级控件，从里到外。坐标是屏幕像素。对方不回答时返回空列表。
        public Task<List<RECT>> Query(int x, int y) => Uia.Run(a => Walk(a, x, y), 1500, new List<RECT>());

        private const int BoundingRectangle = 30001, IsOffscreen = 30022;

        private List<RECT> Walk(IUIAutomation2 automation, int x, int y)
        {
            var found = new List<RECT>();
            if (failed || Native.IsHungAppWindow(window)) return found;
            try
            {
                if (root == null) root = new Node { Element = automation.ElementFromHandle(window), Rect = windowRect };
                var watch = Stopwatch.StartNew();
                var node = root;
                for (int depth = 0; depth < 48 && node != null && watch.ElapsedMilliseconds < 600; depth++)
                {
                    node = Load(automation, node, 0).Where(n => n.Rect.Contains(x, y)).OrderBy(n => n.Rect.Area).FirstOrDefault();
                    if (node != null) found.Add(node.Rect);
                }
            }
            catch (System.Runtime.InteropServices.COMException)
            {
                // 窗口已经关掉（例如弹出的菜单），或者对方不支持。以后不再问它。
                if (root?.Children == null) failed = true;
            }
            found.Reverse();
            return found;
        }

        private List<Node> Load(IUIAutomation2 automation, Node node, int nesting)
        {
            if (node.Children != null) return node.Children;
            var request = automation.CreateCacheRequest();
            request.AddProperty(BoundingRectangle);
            request.AddProperty(IsOffscreen);
            var children = new List<Node>();
            // 先记下空列表：中途出错时，同一处不会反复去问。
            node.Children = children;
            var list = node.Element.FindAllBuildCache(TreeScope.TreeScope_Children, automation.CreateTrueCondition(), request);
            int count = Math.Min(list?.Length ?? 0, 1500);
            for (int i = 0; i < count; i++)
            {
                var e = list.GetElement(i);
                if (e.CachedIsOffscreen != 0) continue;
                var r = e.CachedBoundingRectangle;
                var child = new Node { Element = e, Rect = new RECT(r.left, r.top, r.right, r.bottom).Intersect(windowRect) };
                if (!child.Rect.IsEmpty) children.Add(child);
                // 有的容器自己没有大小，内容却在里面：把里面那一层提上来。
                else if (r.right <= r.left && nesting < 3) children.AddRange(Load(automation, child, nesting + 1));
            }
            return children;
        }
    }

    /// 按下快捷键那一刻，屏幕上有哪些窗口、谁盖着谁。
    public sealed class SelectionLayout
    {
        public sealed class WindowInfo { public IntPtr Handle; public RECT Rect; public ElementTree Elements; }

        public readonly List<WindowInfo> Windows;
        public SelectionLayout(List<WindowInfo> windows) { Windows = windows; }

        public static SelectionLayout Capture()
        {
            var windows = new List<WindowInfo>();
            Native.EnumWindows((h, data) =>
            {
                if (!Native.IsWindowVisible(h) || Native.IsIconic(h) || Native.IsCloaked(h)) return true;
                Native.GetWindowThreadProcessId(h, out uint pid);
                if (pid == FrontWindow.OwnPid) return true;
                long ex = (long)Native.GetWindowLongPtr(h, Native.GWL_EXSTYLE);
                // 鼠标能穿透的窗口是各种软件铺在屏幕上的透明层，不是用户要截的东西。
                if ((ex & Native.WS_EX_TRANSPARENT) != 0) return true;
                if ((ex & Native.WS_EX_LAYERED) != 0 && Native.GetLayeredWindowAttributes(h, out _, out byte alpha, out uint flags) && (flags & 2) != 0 && alpha < 13) return true;
                var name = Native.ClassName(h);
                // 桌面本身由"整块屏幕"那一级代表。
                if (name == "Progman" || name == "WorkerW") return true;
                var r = Native.VisibleBounds(h);
                if (r.Width >= 16 && r.Height >= 16) windows.Add(new WindowInfo { Handle = h, Rect = r, Elements = new ElementTree(h, r) });
                return true;
            }, IntPtr.Zero);
            return new SelectionLayout(windows);
        }

        public WindowInfo WindowAt(int x, int y) => Windows.FirstOrDefault(w => w.Rect.Contains(x, y));

        public static bool NearlyEqual(RECT a, RECT b) =>
            Math.Abs(a.Left - b.Left) <= 2 && Math.Abs(a.Top - b.Top) <= 2 && Math.Abs(a.Width - b.Width) <= 4 && Math.Abs(a.Height - b.Height) <= 4;

        /// 把控件、画面里的矩形、窗口、整块屏幕合成一串候选范围，从小到大。结果相对屏幕左上角。
        public static List<RECT> Candidates(IEnumerable<RECT> elements, RECT? visual, RECT? window, RECT screen, int minimum)
        {
            var found = elements.ToList();
            if (visual != null && !found.Any(f => NearlyEqual(f, visual.Value))) found.Add(visual.Value);
            found = found.OrderBy(f => f.Area).ToList();
            if (window != null) found.Add(window.Value);
            var full = new RECT(0, 0, screen.Width, screen.Height);
            var result = new List<RECT>();
            foreach (var f in found)
            {
                var local = f.Offset(-screen.Left, -screen.Top).Intersect(full);
                if (local.Width < minimum || local.Height < minimum) continue;
                // 几乎一样大的只留外面那个，否则滚一格滚轮看不出变化。
                if (result.Count > 0 && NearlyEqual(result[result.Count - 1], local)) result[result.Count - 1] = local;
                else result.Add(local);
            }
            if (result.Count == 0 || !result[result.Count - 1].Same(full)) result.Add(full);
            return result;
        }
    }
}
