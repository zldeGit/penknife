using System;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

// 和正式程序一致。没有这一行，系统会按很老的版本对待测试程序，https 等行为都不一样。
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]

namespace Toolbox.Tests
{
    /// 极简的测试框架：执行所有名字以 Tests 结尾的静态类里的公开无参方法。
    /// 用法：tests.exe [结果文件] [只跑名字包含这段文字的类]
    public static class Harness
    {
        private static StreamWriter file;
        public static string OutputDirectory;

        [STAThread]
        public static int Main(string[] args)
        {
            OutputDirectory = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "out");
            Directory.CreateDirectory(OutputDirectory);
            if (args.Length > 0 && args[0] != "-") file = new StreamWriter(args[0], false, new System.Text.UTF8Encoding(false)) { AutoFlush = true };
            // 不带命令行窗口编译时没有控制台，设了会报错。
            if (file == null) Console.OutputEncoding = new System.Text.UTF8Encoding(false);
            // 不碰真正的设置、日志和密钥。
            Log.FilePath = Path.Combine(OutputDirectory, "tests.log");
            SettingsFile.Directory = Path.Combine(OutputDirectory, "settings-" + Guid.NewGuid().ToString("N").Substring(0, 8));
            AISettings.KeyAccount = "test-" + Guid.NewGuid().ToString("N");
            // 正式程序里由界面框架装好。没有它，测试里 await 之后的代码会跑到别的线程上。
            System.Threading.SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext());
            var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
            var window = new RawWindow(Native.WS_POPUP, Native.WS_EX_TOOLWINDOW, new RECT(), IntPtr.Zero);
            Shell.Window = HotKeyCenter.Shared.Window = window.Handle;
            Toast.Sink = text => LastToast = text;

            int failed = 0, passed = 0, skipped = 0;
            var filter = args.Length > 1 ? args[1] : "";
            foreach (var type in Assembly.GetExecutingAssembly().GetTypes().Where(t => t.IsClass && t.Name.EndsWith("Tests") && t.Name.Contains(filter)).OrderBy(t => t.Name))
                foreach (var method in type.GetMethods(BindingFlags.Public | BindingFlags.Static | BindingFlags.DeclaredOnly).Where(m => m.GetParameters().Length == 0))
                {
                    var watch = System.Diagnostics.Stopwatch.StartNew();
                    try
                    {
                        method.Invoke(null, null);
                        passed++;
                        Print($"通过  {type.Name}.{method.Name}  {watch.ElapsedMilliseconds}ms");
                    }
                    catch (TargetInvocationException e) when (e.InnerException is SkipException)
                    {
                        skipped++;
                        Print($"跳过  {type.Name}.{method.Name}  要在已登录的桌面上跑");
                    }
                    catch (TargetInvocationException e)
                    {
                        failed++;
                        Print($"失败  {type.Name}.{method.Name}\n      {e.InnerException}");
                    }
                }
            SecretStore.Write(AISettings.KeyAccount, null);
            try { if (Directory.Exists(SettingsFile.Directory)) Directory.Delete(SettingsFile.Directory, true); } catch (IOException) { }
            Print($"共 {passed + failed + skipped} 项，失败 {failed} 项，跳过 {skipped} 项");
            Print("DONE");
            file?.Dispose();
            Environment.Exit(failed);
            return failed;
        }

        public static string LastToast;

        public static void Print(string text)
        {
            if (file != null) file.WriteLine(text);
            else Console.WriteLine(text);
        }
    }

    public sealed class SkipException : Exception { }

    public static class Check
    {
        /// 放在测试开头：ssh 会话里没有桌面，热键、凭据、剪贴板这些用不了，跳过。
        public static void NeedsDesktop()
        {
            if (!Environment.UserInteractive) throw new SkipException();
        }

        public static void That(bool condition, string what)
        {
            if (!condition) throw new Exception("不成立：" + what);
        }

        public static void Equal<T>(T expected, T actual, string what = "")
        {
            if (!Equals(expected, actual)) throw new Exception($"{what} 应为 <{expected}>，实际 <{actual}>");
        }

        /// 处理界面线程上排队的事，直到条件成立或超时。
        public static bool Pump(Func<bool> until, int timeoutMs = 3000)
        {
            var watch = System.Diagnostics.Stopwatch.StartNew();
            while (!until())
            {
                if (watch.ElapsedMilliseconds > timeoutMs) return false;
                var frame = new DispatcherFrame();
                Dispatcher.CurrentDispatcher.BeginInvoke(DispatcherPriority.Background, new Action(() => frame.Continue = false));
                Dispatcher.PushFrame(frame);
                System.Threading.Thread.Sleep(5);
            }
            return true;
        }

        /// 等一个异步操作做完，期间照常处理界面线程上的事。
        public static T Wait<T>(System.Threading.Tasks.Task<T> task, int timeoutMs = 10000)
        {
            if (!Pump(() => task.IsCompleted, timeoutMs)) throw new TimeoutException("等待超时");
            return task.GetAwaiter().GetResult();
        }

        /// 不显示窗口，把一块界面画成 PNG，存到 out 目录，返回画出来的图。light、dark 各出一张。
        public static void Render(Func<FrameworkElement> create, string name, double width, double height, double scale = 2)
        {
            Theme.Load();
            foreach (var dark in new[] { false, true })
            {
                Theme.Apply(dark);
                var host = new System.Windows.Controls.Border { Child = create(), Width = width, Height = height };
                host.SetResourceReference(System.Windows.Controls.Border.BackgroundProperty, "Window");
                System.Windows.Documents.TextElement.SetFontFamily(host, Theme.Font);
                System.Windows.Documents.TextElement.SetFontSize(host, 13);
                // 放进一个不显示的窗口来源里，Loaded 事件才会触发。
                using (var source = new System.Windows.Interop.HwndSource(new System.Windows.Interop.HwndSourceParameters("render") { Width = 1, Height = 1, WindowStyle = Native.WS_POPUP }))
                {
                    source.SizeToContent = SizeToContent.Manual;
                    source.RootVisual = host;
                    host.Measure(new Size(width, height));
                    host.Arrange(new Rect(0, 0, width, height));
                    host.UpdateLayout();
                    Pump(() => false, 120);
                    host.Measure(new Size(width, height));
                    host.Arrange(new Rect(0, 0, width, height));
                    host.UpdateLayout();
                    var bitmap = new RenderTargetBitmap((int)(width * scale), (int)(height * scale), 96 * scale, 96 * scale, PixelFormats.Pbgra32);
                    bitmap.Render(host);
                    File.WriteAllBytes(Path.Combine(Harness.OutputDirectory, name + (dark ? "-深色" : "-浅色") + ".png"), Images.ToPng(bitmap));
                }
            }
            Theme.Apply(false);
        }
    }
}
