using System;
using System.IO;
using System.Text;

namespace Toolbox
{
    /// 简单的运行日志，写在 %LOCALAPPDATA%\Toolbox\toolbox.log。超过 1 MB 就从头写。
    /// 不记录剪贴板内容、按键和密钥。
    public static class Log
    {
        private static readonly object gate = new object();
        /// 测试时改到临时目录。
        public static string FilePath = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Toolbox", "toolbox.log");

        public static void Info(string message)
        {
            lock (gate)
            {
                try
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(FilePath));
                    var file = new FileInfo(FilePath);
                    bool append = file.Exists && file.Length < 1_000_000;
                    using (var w = new StreamWriter(FilePath, append, Encoding.UTF8))
                        w.WriteLine(DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff ") + message);
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
        }
    }
}
