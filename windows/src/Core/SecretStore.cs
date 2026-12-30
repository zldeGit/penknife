using System;
using System.Runtime.InteropServices;
using System.Text;

namespace Toolbox
{
    /// 把密钥存进系统的"凭据管理器"。内容由系统加密，不会出现在设置文件里。
    public static class SecretStore
    {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct CREDENTIAL
        {
            public int Flags, Type;
            public string TargetName, Comment;
            public long LastWritten;
            public int CredentialBlobSize;
            public IntPtr CredentialBlob;
            public int Persist, AttributeCount;
            public IntPtr Attributes;
            public string TargetAlias, UserName;
        }

        [DllImport("advapi32", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool CredWrite(ref CREDENTIAL c, int flags);
        [DllImport("advapi32", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool CredRead(string target, int type, int flags, out IntPtr c);
        [DllImport("advapi32", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool CredDelete(string target, int type, int flags);
        [DllImport("advapi32")] private static extern void CredFree(IntPtr p);

        private static string Target(string account) => "Toolbox/" + account;

        public static string Read(string account)
        {
            if (!CredRead(Target(account), 1, 0, out var p)) return null;
            try
            {
                var c = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));
                if (c.CredentialBlobSize <= 0) return null;
                var data = new byte[c.CredentialBlobSize];
                Marshal.Copy(c.CredentialBlob, data, 0, data.Length);
                return Encoding.UTF8.GetString(data);
            }
            finally { CredFree(p); }
        }

        /// 传空表示删除。返回是否成功。
        public static bool Write(string account, string value)
        {
            if (string.IsNullOrEmpty(value))
                return CredDelete(Target(account), 1, 0) || Marshal.GetLastWin32Error() == 1168;
            var data = Encoding.UTF8.GetBytes(value);
            var blob = Marshal.AllocHGlobal(data.Length);
            try
            {
                Marshal.Copy(data, 0, blob, data.Length);
                var c = new CREDENTIAL
                {
                    // Persist = 2：只留在这台电脑上，不随账号同步。
                    Type = 1, TargetName = Target(account), CredentialBlobSize = data.Length, CredentialBlob = blob, Persist = 2, UserName = "toolbox",
                };
                return CredWrite(ref c, 0);
            }
            finally { Marshal.FreeHGlobal(blob); }
        }
    }
}
