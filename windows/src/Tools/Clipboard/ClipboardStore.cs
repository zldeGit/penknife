using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Threading.Tasks;
using System.Windows.Threading;

namespace Toolbox
{
    /// 剪贴板历史里的一条记录：一段文字，或一张图片。
    public sealed class ClipboardItem
    {
        public string Id = Guid.NewGuid().ToString("D");
        /// 文字内容。图片条目为 null。
        public string Text;
        /// 图片文件名。图片本身存在磁盘上的 clipboard 文件夹里，内存里只留这个名字。文字条目为 null。
        public string ImageFile;
        /// 图片内容的指纹，用来判断"是不是同一张图又复制了一遍"。
        public string ImageHash;
        public int Width, Height;
        /// 最近一次被复制（或被粘贴）的时间。
        public DateTime Date = DateTime.UtcNow;
        /// 置顶的条目排在最前面，清理旧记录时不会被删。
        public bool IsPinned;

        public bool IsImage => ImageFile != null;

        /// 列表里显示的预览文字：去掉开头的空白，最多取前 300 个字。
        public string Preview
        {
            get
            {
                int start = 0;
                while (start < Text.Length && char.IsWhiteSpace(Text[start])) start++;
                return Text.Substring(start, Math.Min(300, Text.Length - start));
            }
        }

        // 字段名和 Mac 版的历史文件一致。
        public Dictionary<string, object> ToJson()
        {
            var d = new Dictionary<string, object>
            {
                ["id"] = Id, ["kind"] = IsImage ? "image" : "text", ["isPinned"] = IsPinned,
                ["date"] = Date.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture),
            };
            if (!IsImage) { d["text"] = Text; return d; }
            d["imageFileName"] = ImageFile;
            d["imageHash"] = ImageHash;
            d["pixelWidth"] = Width;
            d["pixelHeight"] = Height;
            return d;
        }

        /// 看不懂的返回 null。
        public static ClipboardItem FromJson(object o)
        {
            var d = o.Dict();
            var item = new ClipboardItem { Id = d.Str("id", Guid.NewGuid().ToString("D")), IsPinned = d.Bool("isPinned") };
            if (DateTime.TryParse(d.Str("date"), CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out var date)) item.Date = date;
            if (d.Str("kind") != "image") return (item.Text = d.Str("text")) == null ? null : item;
            item.ImageFile = d.Str("imageFileName");
            item.ImageHash = d.Str("imageHash");
            item.Width = d.Int("pixelWidth");
            item.Height = d.Int("pixelHeight");
            // 文件名只能是名字，不能带路径：删记录时会按它删文件。
            return item.ImageFile == null || item.ImageFile != Path.GetFileName(item.ImageFile) ? null : item;
        }
    }

    /// 历史记录本身：增删改、上限、存盘。只在界面线程上用。
    public sealed class ClipboardStore : IDisposable
    {
        public const int MaxTextItems = 200, MaxImageItems = 30;
        /// 单条文字超过这么多字符就不记，免得一次复制一个大文件把历史撑爆。
        public const int MaxTextLength = 200_000;
        /// 单张图片（存成 PNG 后）超过这么多字节就不记。
        public const int MaxImageBytes = 40_000_000;
        public const string HistoryFile = "clipboard-history.json";

        private readonly List<ClipboardItem> items = new List<ClipboardItem>();
        /// 最近的排在最前面。
        public IReadOnlyList<ClipboardItem> Items => items;
        public event Action Changed;

        public static string ImagesDirectory => SettingsFile.PathOf("clipboard");
        public static string PathOf(ClipboardItem item) => Path.Combine(ImagesDirectory, item.ImageFile);

        private readonly DispatcherTimer saveTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
        private readonly object fileGate = new object();
        // 每改一次加一。磁盘上的比内存里的旧，就是还没存。
        private int version, savedVersion;

        public ClipboardStore()
        {
            saveTimer.Tick += (s, e) => { saveTimer.Stop(); SaveInBackground(); };
            if (!(SettingsFile.Load(HistoryFile) is List<object> saved)) return;
            // 图片文件被手动删掉的条目不要了。
            items.AddRange(saved.Select(ClipboardItem.FromJson).Where(i => i != null && (!i.IsImage || File.Exists(PathOf(i)))));
            RemoveStrayImages();
        }

        /// 图片先写文件、后进历史，中间断电会留下没人认领的文件。
        private void RemoveStrayImages()
        {
            if (!Directory.Exists(ImagesDirectory)) return;
            var known = new HashSet<string>(items.Where(i => i.IsImage).Select(i => i.ImageFile), StringComparer.OrdinalIgnoreCase);
            foreach (var path in Directory.GetFiles(ImagesDirectory, "*.png").Where(p => !known.Contains(Path.GetFileName(p)))) DeleteFile(path);
        }

        // MARK: 增删改

        /// 记一条文字。同样的内容已经有了，就把原来那条挪到最上面，不重复记。
        public ClipboardItem AddText(string text)
        {
            var item = items.Find(i => !i.IsImage && i.Text == text);
            if (item == null)
            {
                item = new ClipboardItem { Text = text };
                items.Insert(0, item);
                Trim();
                NoteChange();
            }
            else MoveToTop(item);
            return item;
        }

        /// 把图片写进文件夹，返回还没进历史的条目；写不进去返回 null。可以在后台线程上调用。
        public static ClipboardItem SaveImage(byte[] png, int width, int height)
        {
            var item = new ClipboardItem { Width = width, Height = height };
            item.ImageFile = item.Id + ".png";
            using (var sha = SHA256.Create()) item.ImageHash = string.Concat(sha.ComputeHash(png).Select(b => b.ToString("x2")));
            try
            {
                Directory.CreateDirectory(ImagesDirectory);
                SettingsFile.WriteAtomically(PathOf(item), png);
                return item;
            }
            catch (Exception e) when (e is IOException || e is UnauthorizedAccessException)
            {
                Log.Info("保存剪贴板图片失败：" + e.Message);
                return null;
            }
        }

        /// 收下一张已经写好文件的图片。同一张图又复制了一遍时，用原来那条，新写的文件不要了。
        public void AddImage(ClipboardItem image)
        {
            var existing = items.Find(i => i.IsImage && i.ImageHash == image.ImageHash);
            if (existing != null)
            {
                DeleteFile(PathOf(image));
                MoveToTop(existing);
                return;
            }
            items.Insert(0, image);
            Trim();
            NoteChange();
        }

        /// 刚用过的最可能马上再用，所以排到最上面。
        public void MoveToTop(ClipboardItem item)
        {
            if (!items.Remove(item)) return;
            item.Date = DateTime.UtcNow;
            items.Insert(0, item);
            NoteChange();
        }

        public void TogglePin(ClipboardItem item)
        {
            item.IsPinned = !item.IsPinned;
            NoteChange();
        }

        public void Remove(ClipboardItem item) => RemoveWhere(i => i == item);

        public void Clear(bool keepPinned) => RemoveWhere(i => !(keepPinned && i.IsPinned));

        /// 删掉内容和这段密钥相同的条目，并马上存盘。历史文件是不加密的普通文件，密钥不能留在里面。
        public void Forget(string secret)
        {
            if (RemoveWhere(i => !i.IsImage && i.Text.Trim() == secret)) SaveNow();
        }

        private bool RemoveWhere(Predicate<ClipboardItem> match)
        {
            var removed = items.FindAll(match);
            if (removed.Count == 0) return false;
            items.RemoveAll(match);
            foreach (var item in removed.Where(i => i.IsImage)) DeleteFile(PathOf(item));
            NoteChange();
            return true;
        }

        /// 超出条数上限时，从最旧的开始删。置顶的不删，也不占名额。
        private void Trim()
        {
            foreach (var image in new[] { false, true })
                foreach (var item in items.Where(i => i.IsImage == image && !i.IsPinned).Skip(image ? MaxImageItems : MaxTextItems).ToList())
                {
                    items.Remove(item);
                    if (image) DeleteFile(PathOf(item));
                }
        }

        private static void DeleteFile(string path)
        {
            try { File.Delete(path); }
            catch (Exception e) when (e is IOException || e is UnauthorizedAccessException) { Log.Info("删除剪贴板图片失败：" + e.Message); }
        }

        // MARK: 存盘

        /// 历史变了之后过 1 秒再存盘。连着复制好几样东西时只写一次文件，不是每次都写。
        private void NoteChange()
        {
            version++;
            saveTimer.Stop();
            saveTimer.Start();
            Changed?.Invoke();
        }

        private void SaveInBackground()
        {
            // 清单在界面线程上取好，后台只管写。
            var data = items.Select(i => i.ToJson()).ToList();
            int current = version;
            Task.Run(() => Write(data, current));
        }

        private void Write(List<Dictionary<string, object>> data, int current)
        {
            lock (fileGate)
            {
                if (savedVersion < current && SettingsFile.Save(HistoryFile, data, pretty: false)) savedVersion = current;
            }
        }

        /// 还有没存的就当场存完。退出和关机时用。
        public void SaveNow()
        {
            saveTimer.Stop();
            lock (fileGate) if (savedVersion == version) return;
            Write(items.Select(i => i.ToJson()).ToList(), version);
        }

        public void Dispose()
        {
            SaveNow();
            Changed = null;
        }
    }
}
