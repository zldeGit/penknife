using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Controls;

namespace Toolbox
{
    /// Penknife 里的一个工具。加新工具：写一个类实现它，再到 App/ToolboxApp.cs 的清单里加一行。
    public interface ITool : IDisposable
    {
        /// 固定的英文编号，用来跳转到它的设置页。
        string Id { get; }
        string Title { get; }
        /// 图标字体里的一个字符，见 Glyphs。
        string IconGlyph { get; }
        /// 新建这个工具的设置页。窗口关掉后页面会被丢弃，下次打开再建。
        FrameworkElement CreatePage();
        /// 托盘菜单里属于这个工具的几项（MenuItem 或 Separator）。每次弹出菜单时现取，没有就返回空。
        IEnumerable<object> TrayItems();
    }

    /// 各工具和外壳之间的联系都走这里，工具之间不直接引用。
    public static class Shell
    {
        /// 一直存在、不显示的主窗口。登记系统热键、写剪贴板都以它的名义。
        public static IntPtr Window;

        /// 主窗口收到的系统消息：消息编号、两个参数。需要电源、显示器变化这类通知的工具在这里听。
        public static event Action<int, IntPtr, IntPtr> Message;
        public static void RaiseMessage(int message, IntPtr w, IntPtr l) => Message?.Invoke(message, w, l);

        /// 正在框选截图时为 true。点击光圈这类会出现在画面里的东西要避开。
        public static event Action<bool> CaptureActiveChanged;
        public static void SetCaptureActive(bool active) => CaptureActiveChanged?.Invoke(active);

        /// 打开主窗口并切到某个工具的设置页。由外壳填入。
        public static Action<string> OpenPage = id => { };
    }

    /// 设置页的底子：工具的状态一变就整页重建。输入框正在打字时不要触发 changed，否则焦点会丢。
    public sealed class LivePage : ContentControl
    {
        private readonly Func<UIElement> build;
        private double scroll;

        /// subscribe、unsubscribe 用来挂上和摘掉工具的"状态变了"事件；onShown 在每次显示时先执行一次。
        public LivePage(Func<UIElement> build, Action<Action> subscribe, Action<Action> unsubscribe, Action onShown = null)
        {
            this.build = build;
            Focusable = false;
            Loaded += (s, e) =>
            {
                onShown?.Invoke();
                Rebuild();
                subscribe(Rebuild);
            };
            Unloaded += (s, e) => unsubscribe(Rebuild);
        }

        public void Rebuild()
        {
            var old = FindScroll(Content as DependencyObject);
            if (old != null) scroll = old.VerticalOffset;
            Content = build();
            if (scroll > 0) Dispatcher.BeginInvoke(new Action(() => FindScroll(Content as DependencyObject)?.ScrollToVerticalOffset(scroll)), System.Windows.Threading.DispatcherPriority.Loaded);
        }

        private static ScrollViewer FindScroll(DependencyObject root)
        {
            if (root == null) return null;
            if (root is ScrollViewer s) return s;
            foreach (var child in LogicalTreeHelper.GetChildren(root))
                if (child is DependencyObject d && FindScroll(d) is ScrollViewer found) return found;
            return null;
        }
    }
}
