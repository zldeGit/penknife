namespace Toolbox.Tests
{
    public static class AppShellTests
    {
        public static void 主窗口外观()
        {
            // 免得测试期间用户点鼠标时屏幕上冒出光圈。
            InputDevicesTool.Passive = true;
            var tools = ToolboxApp.CreateTools();
            Check.Equal(7, tools.Count, "启动成功的工具数");
            try { Check.Render(() => { var w = new MainWindow(tools); var c = (System.Windows.FrameworkElement)w.Content; w.Content = null; return c; }, "主窗口", 900, 640, 1.5); }
            finally { foreach (var t in tools) t.Dispose(); }
        }
    }
}
