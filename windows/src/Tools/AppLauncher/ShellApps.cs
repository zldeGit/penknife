using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media.Imaging;

namespace Toolbox
{
    /// 向系统要"开始菜单里的全部应用"（系统内部叫 AppsFolder），以及应用的图标、窗口自带的应用编号。
    public static class ShellApps
    {
        private const string Folder = "shell:AppsFolder\\";

        /// 列出全部应用，不排序、不过滤。要在 STA 线程上调用，约一两秒。
        public static List<AppEntry> Enumerate()
        {
            var found = new List<AppEntry>();
            var folder = Item("shell:AppsFolder");
            if (folder == null) return found;
            IEnumShellItems items = null;
            try
            {
                var handler = EnumItems;
                var type = typeof(IEnumShellItems).GUID;
                if (folder.BindToHandler(IntPtr.Zero, ref handler, ref type, out var o) != 0) return found;
                items = (IEnumShellItems)o;
                while (items.Next(1, out var item, out _) == 0 && item != null)
                {
                    try
                    {
                        // 相对于这个文件夹的"解析名"就是应用编号。
                        var id = Name(item, 0x80018001);
                        var name = Name(item, 0);
                        if (string.IsNullOrEmpty(id) || string.IsNullOrEmpty(name)) continue;
                        found.Add(new AppEntry { Name = name, AppId = id, Path = Text(item, TargetPath), Arguments = Text(item, TargetArguments).Trim() });
                    }
                    finally { Marshal.ReleaseComObject(item); }
                }
            }
            finally
            {
                if (items != null) Marshal.ReleaseComObject(items);
                Marshal.ReleaseComObject(folder);
            }
            return found;
        }

        /// 在单独的 STA 线程上做一件事。系统的外壳接口要求这样，线程池的线程不行。
        public static void RunInBackground(string name, Action action)
        {
            var thread = new Thread(() =>
            {
                try { action(); }
                catch (Exception e) { Log.Info($"{name}时出错：{e.Message}"); }
            }) { IsBackground = true, Name = name };
            thread.SetApartmentState(ApartmentState.STA);
            thread.Start();
        }

        public static string LaunchPath(string appId) => Folder + appId;

        /// 系统现在还认不认这个应用编号。软件更新、卸载后旧编号会失效。
        public static bool Exists(string appId)
        {
            var item = Item(Folder + appId);
            if (item == null) return false;
            Marshal.ReleaseComObject(item);
            return true;
        }

        /// 应用的图标，边长 size 像素；取不到返回 null。
        public static BitmapSource Icon(AppEntry entry, int size)
        {
            var item = entry.AppId.Length > 0 ? Item(Folder + entry.AppId) : null;
            if (item == null && entry.Path.Length > 0) item = Item(entry.Path);
            if (item == null) return null;
            var bitmap = IntPtr.Zero;
            try
            {
                if (((IShellItemImageFactory)item).GetImage(new Native.SIZE(size, size), 0, out bitmap) != 0) return null;
                var image = Imaging.CreateBitmapSourceFromHBitmap(bitmap, IntPtr.Zero, Int32Rect.Empty, BitmapSizeOptions.FromEmptyOptions());
                image.Freeze();
                return image;
            }
            finally
            {
                if (bitmap != IntPtr.Zero) Native.DeleteObject(bitmap);
                Marshal.ReleaseComObject(item);
            }
        }

        /// 窗口自己声明的应用编号，没有声明时是空字符串。
        public static string WindowAppId(IntPtr window)
        {
            var type = typeof(IPropertyStore).GUID;
            if (SHGetPropertyStoreForWindow(window, ref type, out var store) != 0 || store == null) return "";
            try
            {
                var key = AppUserModelId;
                if (store.GetValue(ref key, out var value) != 0) return "";
                // 31 是普通的 Unicode 文字，其他类型都不是编号。
                var text = value.Type == 31 ? Marshal.PtrToStringUni(value.Pointer) : "";
                PropVariantClear(ref value);
                return text ?? "";
            }
            finally { Marshal.ReleaseComObject(store); }
        }

        private static IShellItem2 Item(string name)
        {
            var type = typeof(IShellItem2).GUID;
            return SHCreateItemFromParsingName(name, IntPtr.Zero, ref type, out var item) == 0 ? item : null;
        }

        private static string Name(IShellItem2 item, uint form) =>
            item.GetDisplayName(form, out var p) == 0 ? Take(p) : "";

        private static string Text(IShellItem2 item, PROPERTYKEY key) =>
            item.GetString(ref key, out var p) == 0 ? Take(p) : "";

        private static string Take(IntPtr p)
        {
            var text = Marshal.PtrToStringUni(p);
            Marshal.FreeCoTaskMem(p);
            return text ?? "";
        }

        // MARK: 系统接口声明

        private static readonly Guid EnumItems = new Guid("94f60519-2850-4924-aa5a-d15e84868039");
        private static readonly PROPERTYKEY
            TargetPath = new PROPERTYKEY("B9B4B3FC-2B51-4A42-B5D8-324146AFCF25", 2),
            TargetArguments = new PROPERTYKEY("436F2667-14E2-4FEB-B30A-146C53B5B674", 100),
            AppUserModelId = new PROPERTYKEY("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3", 5);

        [StructLayout(LayoutKind.Sequential)]
        private struct PROPERTYKEY
        {
            public Guid Format; public int Id;
            public PROPERTYKEY(string format, int id) { Format = new Guid(format); Id = id; }
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct PROPVARIANT { public ushort Type, R1, R2, R3; public IntPtr Pointer, Extra; }

        [DllImport("shell32", CharSet = CharSet.Unicode)]
        private static extern int SHCreateItemFromParsingName(string name, IntPtr context, ref Guid type, out IShellItem2 item);
        [DllImport("shell32")]
        private static extern int SHGetPropertyStoreForWindow(IntPtr window, ref Guid type, out IPropertyStore store);
        [DllImport("ole32")] private static extern int PropVariantClear(ref PROPVARIANT value);

        // 接口里方法的顺序必须和系统一致；用不到的只占位。
        [ComImport, Guid("7e9fb0d3-919f-4307-ab2e-9b1860310c93"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IShellItem2
        {
            [PreserveSig] int BindToHandler(IntPtr context, ref Guid handler, ref Guid type, [MarshalAs(UnmanagedType.IUnknown)] out object result);
            void GetParent();
            [PreserveSig] int GetDisplayName(uint form, out IntPtr name);
            void GetAttributes();
            void Compare();
            void GetPropertyStore();
            void GetPropertyStoreWithCreateObject();
            void GetPropertyStoreForKeys();
            void GetPropertyDescriptionList();
            void Update();
            void GetProperty();
            void GetCLSID();
            void GetFileTime();
            void GetInt32();
            [PreserveSig] int GetString(ref PROPERTYKEY key, out IntPtr text);
        }

        [ComImport, Guid("70629033-e363-4a28-a567-0db78006e6d7"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IEnumShellItems
        {
            [PreserveSig] int Next(uint count, out IShellItem2 item, out uint fetched);
        }

        [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IShellItemImageFactory
        {
            [PreserveSig] int GetImage(Native.SIZE size, int flags, out IntPtr bitmap);
        }

        [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IPropertyStore
        {
            void GetCount();
            void GetAt();
            [PreserveSig] int GetValue(ref PROPERTYKEY key, out PROPVARIANT value);
        }
    }

    /// 在后台一个一个取图标，最后要的最先取：滚动列表时，眼前这几行先出来。
    public sealed class IconLoader : IDisposable
    {
        private readonly BlockingCollection<Action> work = new BlockingCollection<Action>(new ConcurrentStack<Action>());
        private readonly Dictionary<string, BitmapSource> cache = new Dictionary<string, BitmapSource>();
        private readonly System.Windows.Threading.Dispatcher dispatcher = System.Windows.Threading.Dispatcher.CurrentDispatcher;
        private volatile bool closed;

        public IconLoader()
        {
            ShellApps.RunInBackground("读取应用图标", () =>
            {
                foreach (var action in work.GetConsumingEnumerable())
                    if (!closed) action();
            });
        }

        /// 取好后在界面线程上回调。已经取过的马上回调。
        public void Get(AppEntry entry, Action<BitmapSource> done)
        {
            if (closed) return;
            if (cache.TryGetValue(entry.Id, out var known)) { done(known); return; }
            work.Add(() =>
            {
                BitmapSource image = null;
                try { image = ShellApps.Icon(entry, 56); }
                catch (Exception e) { Log.Info($"读取 {entry.Name} 的图标失败：{e.Message}"); }
                dispatcher.BeginInvoke(new Action(() =>
                {
                    if (closed) return;
                    cache[entry.Id] = image;
                    done(image);
                }));
            });
        }

        public void Dispose()
        {
            if (closed) return;
            closed = true;
            cache.Clear();
            work.CompleteAdding();
        }
    }
}
