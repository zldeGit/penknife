using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace Toolbox
{
    /// 设置文件，每个工具一份，放在 %APPDATA%\Toolbox。
    public static class SettingsFile
    {
        /// 测试时改到临时目录，免得动到真正的设置。
        public static string Directory = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Toolbox");

        public static string PathOf(string name) => Path.Combine(Directory, name);

        /// 文件不存在时返回 null；内容坏了时把坏文件改名留底，再返回 null。
        public static object Load(string name)
        {
            var path = PathOf(name);
            try
            {
                if (!File.Exists(path)) return null;
                return Json.Parse(ReadPatiently(path));
            }
            catch (FormatException e)
            {
                Log.Info($"设置文件 {name} 读不懂，已改名留底：{e.Message}");
                try { File.Copy(path, path + ".bad", true); } catch (IOException) { }
                return null;
            }
            catch (Exception e) when (e is IOException || e is UnauthorizedAccessException)
            {
                Log.Info($"读取 {name} 失败：{e.Message}");
                lock (unread) unread.Add(name);
                return null;
            }
        }

        /// 这次启动没能读出来的文件。程序里现在是默认值，存盘前要先把原来那份留底，不能直接盖掉。
        private static readonly HashSet<string> unread = new HashSet<string>();

        /// 杀毒软件、同步软件可能正占着文件，隔一会儿再试。
        private static string ReadPatiently(string path)
        {
            for (int i = 0; ; i++)
            {
                try { return File.ReadAllText(path, Encoding.UTF8); }
                catch (IOException) when (i < 10) { System.Threading.Thread.Sleep(50); }
            }
        }

        /// 先写到旁边的临时文件再替换，写到一半断电也不会弄坏原来那份。
        public static bool Save(string name, object value, bool pretty = true)
        {
            var path = PathOf(name);
            try
            {
                System.IO.Directory.CreateDirectory(Directory);
                lock (unread)
                {
                    if (unread.Contains(name))
                    {
                        File.Copy(path, path + ".old", true);
                        unread.Remove(name);
                    }
                }
                WriteAtomically(path, Encoding.UTF8.GetBytes(Json.Write(value, pretty)));
                return true;
            }
            catch (Exception e) when (e is IOException || e is UnauthorizedAccessException)
            {
                Log.Info($"保存 {name} 失败：{e.Message}");
                return false;
            }
        }

        public static void WriteAtomically(string path, byte[] data)
        {
            var temp = path + ".tmp";
            using (var f = new FileStream(temp, FileMode.Create, FileAccess.Write))
            {
                f.Write(data, 0, data.Length);
                // 真正写到磁盘上再去替换，否则断电后可能留下一个内容全是 0 的文件。
                f.Flush(true);
            }
            if (File.Exists(path)) File.Replace(temp, path, null);
            else File.Move(temp, path);
        }
    }
}
