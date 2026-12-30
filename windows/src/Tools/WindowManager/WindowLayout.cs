using System;

namespace Toolbox
{
    /// 可以对窗口做的每一种摆放动作。名字会写进设置文件，不要改。
    public enum WindowAction { LeftHalf, RightHalf, TopHalf, BottomHalf, Maximize, CompactCenter, Center, NextDisplay }

    /// 算窗口该摆到哪里。只做计算，不碰真实窗口，方便单独测试。
    public static class WindowLayout
    {
        /// "缩小居中"之后，窗口占屏幕可用区域的比例：宽六成、高七成。
        /// 放得下大多数窗口的内容，四周又留出一圈，能看到后面的东西。想调就改这两个数。
        public const double CompactWidth = 0.6, CompactHeight = 0.7;

        /// frame 是窗口现在看得见的边界，area 是所在显示器的可用区域，next 是下一块显示器的可用区域。
        public static RECT Target(WindowAction action, RECT frame, RECT area, RECT next, bool resizable)
        {
            int midX = area.Left + area.Width / 2, midY = area.Top + area.Height / 2;
            // 大小固定的窗口没法缩，"缩小居中"就只居中。
            if (!resizable && action == WindowAction.CompactCenter) action = WindowAction.Center;
            var target = area;
            switch (action)
            {
                case WindowAction.LeftHalf: target.Right = midX; break;
                case WindowAction.RightHalf: target.Left = midX; break;
                case WindowAction.TopHalf: target.Bottom = midY; break;
                case WindowAction.BottomHalf: target.Top = midY; break;
                case WindowAction.CompactCenter:
                    target = Centered(Round(area.Width * CompactWidth), Round(area.Height * CompactHeight), area);
                    break;
                case WindowAction.Center:
                    target = Centered(Math.Min(frame.Width, area.Width), Math.Min(frame.Height, area.Height), area);
                    break;
                case WindowAction.NextDisplay:
                    target = Scaled(frame, area, next);
                    break;
            }
            if (resizable) return target;
            // 只挪不缩：放到目标位置的左上角，放不下时往回收，不超出屏幕。
            return Placed(target.Left, target.Top, frame.Width, frame.Height, action == WindowAction.NextDisplay ? next : area);
        }

        private static RECT Centered(int width, int height, RECT area)
        {
            int x = area.Left + (area.Width - width) / 2, y = area.Top + (area.Height - height) / 2;
            return new RECT(x, y, x + width, y + height);
        }

        /// 按比例搬到另一块显示器：原来离左边四分之一、占一半宽，搬过去还是这样。
        private static RECT Scaled(RECT frame, RECT from, RECT to)
        {
            if (from.IsEmpty) return to;
            double kx = (double)to.Width / from.Width, ky = (double)to.Height / from.Height;
            return Placed(to.Left + Round((frame.Left - from.Left) * kx), to.Top + Round((frame.Top - from.Top) * ky),
                Math.Min(Round(frame.Width * kx), to.Width), Math.Min(Round(frame.Height * ky), to.Height), to);
        }

        /// 有最小尺寸的窗口缩不到目标那么小，会从目标位置往右、往下撑出去。按它实际的大小往回收，不超出屏幕。
        public static RECT FitActual(RECT target, RECT actual, RECT area) =>
            actual.Width <= target.Width + 2 && actual.Height <= target.Height + 2 ? target
            : Placed(target.Left, target.Top, Math.Max(actual.Width, target.Width), Math.Max(actual.Height, target.Height), area);

        /// 比区域还大时，左上角对齐，保证标题栏够得着。
        private static RECT Placed(int x, int y, int width, int height, RECT area)
        {
            x = Math.Max(Math.Min(x, area.Right - width), area.Left);
            y = Math.Max(Math.Min(y, area.Bottom - height), area.Top);
            return new RECT(x, y, x + width, y + height);
        }

        private static int Round(double v) => (int)Math.Round(v, MidpointRounding.AwayFromZero);

        /// 要让看得见的边落在 target 上，该给系统什么矩形。window 和 visible 是同一时刻量的，差出来的就是透明边。
        public static RECT WithMargins(RECT target, RECT window, RECT visible) => new RECT(
            target.Left - (visible.Left - window.Left), target.Top - (visible.Top - window.Top),
            target.Right + (window.Right - visible.Right), target.Bottom + (window.Bottom - visible.Bottom));

        /// 窗口算在哪块显示器上：重叠面积最大的那块；完全不重叠时算第一块。
        public static int IndexOf(RECT frame, RECT[] displays)
        {
            int best = 0;
            long bestArea = 0;
            for (int i = 0; i < displays.Length; i++)
            {
                long area = displays[i].Intersect(frame).Area;
                if (area > bestArea) { bestArea = area; best = i; }
            }
            return best;
        }

        /// 没有标题栏、又盖住整块显示器的窗口是全屏。
        /// 任务栏自动隐藏时，无边框窗口最大化后也盖满整块显示器，那不算全屏。
        public static bool IsFullScreen(RECT visible, bool hasCaption, bool maximized, RECT bounds, RECT work) =>
            !hasCaption && visible.Intersect(bounds).Same(bounds) && !(maximized && work.Same(bounds));

        public static bool Near(RECT a, RECT b) =>
            Math.Abs(a.Left - b.Left) <= 2 && Math.Abs(a.Top - b.Top) <= 2 && Math.Abs(a.Right - b.Right) <= 2 && Math.Abs(a.Bottom - b.Bottom) <= 2;
    }
}
