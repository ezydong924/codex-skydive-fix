// applink.cs - read / back up / rebuild Windows "AppExecLink" reparse points.
//
// AppExecLink (tag 0x8000001B, version 3) is the reparse point Windows puts in
//   %LOCALAPPDATA%\Microsoft\WindowsApps\<PackageFamilyName>\<alias>.exe
// for every <AppExecutionAlias> declared in an MSIX/Appx manifest.
//
// Reparse data layout (after the 8-byte REPARSE_DATA_BUFFER header):
//   DWORD   version (= 3)
//   WCHAR[] packageFamilyName   (e.g. OpenAI.Codex_2p2nqsd0c76g0)
//   WCHAR[] entryId             (e.g. OpenAI.Codex_2p2nqsd0c76g0!App)
//   WCHAR[] targetPath          (e.g. C:\Program Files\WindowsApps\<pkg>\app\ChatGPT.exe)
//   WCHAR[] tail                (e.g. "0")
//
// Notes:
//  * Opening an existing AppExecLink for write fails (Win32 error 5), and a
//    plain read without FILE_FLAG_OPEN_REPARSE_POINT fails with error 1920.
//    That is why "rawset"/"rawfile" expect a *fresh empty file*: rename the
//    original alias away, create an empty file with the same name, then call
//    "rawset" (or "rawfile" with a saved backup) on it.
//  * Build with the in-box compiler:
//      C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /out:applink.exe applink.cs
//
// Modes:
//   applink dump    <path>                        print reparse info
//   applink backup  <path> <rawfile>              save the whole reparse buffer
//   applink set     <path> <newTarget>            retarget an existing reparse (usually fails, see above)
//   applink restore <path> <rawfile>              apply a backup to an existing reparse (usually fails)
//   applink rawset  <path> <pkgId> <entryId> <target>   write a fresh AppExecLink (path = empty/new file)
//   applink rawfile <path> <rawfile>              write a fresh AppExecLink from a backup buffer

using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

class AppLink {
    const uint GENERIC_READ = 0x80000000, GENERIC_WRITE = 0x40000000;
    const uint FILE_SHARE_ALL = 7;
    const uint OPEN_EXISTING = 3;
    const uint FILE_FLAG_BACKUP_SEMANTICS = 0x02000000, FILE_FLAG_OPEN_REPARSE_POINT = 0x00200000;
    const uint FSCTL_GET_REPARSE_POINT = 0x000900A8, FSCTL_SET_REPARSE_POINT = 0x000900A4;
    const uint IO_REPARSE_TAG_APPEXECLINK = 0x8000001B;

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern IntPtr CreateFile(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(IntPtr h, uint code, byte[] inBuf, int inSize, byte[] outBuf, int outSize, out int ret, IntPtr ov);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    static IntPtr INVALID = new IntPtr(-1);

    static byte[] GetReparse(string path) {
        IntPtr h = CreateFile(path, GENERIC_READ, FILE_SHARE_ALL, IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
        if (h == INVALID) throw new Exception("open fail " + Marshal.GetLastWin32Error());
        try {
            byte[] buf = new byte[16384]; int ret;
            if (!DeviceIoControl(h, FSCTL_GET_REPARSE_POINT, null, 0, buf, buf.Length, out ret, IntPtr.Zero))
                throw new Exception("GET fail " + Marshal.GetLastWin32Error());
            byte[] res = new byte[ret];
            Array.Copy(buf, res, ret);
            return res;
        } finally { CloseHandle(h); }
    }

    static byte[] Concat(params byte[][] arrs) {
        int n = 0; foreach (var a in arrs) n += a.Length;
        byte[] r = new byte[n]; int o = 0;
        foreach (var a in arrs) { Array.Copy(a, 0, r, o, a.Length); o += a.Length; }
        return r;
    }
    static byte[] WStr(string s) { return Encoding.Unicode.GetBytes(s + "\0"); }

    static void SetReparse(string path, byte[] data) {
        IntPtr h = CreateFile(path, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_ALL, IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, IntPtr.Zero);
        if (h == INVALID) throw new Exception("open(write) fail " + Marshal.GetLastWin32Error());
        try {
            byte[] buf = new byte[8 + data.Length];
            Array.Copy(BitConverter.GetBytes((uint)IO_REPARSE_TAG_APPEXECLINK), 0, buf, 0, 4);
            Array.Copy(BitConverter.GetBytes((ushort)data.Length), 0, buf, 4, 2);
            // reserved = 0
            Array.Copy(data, 0, buf, 8, data.Length);
            int ret;
            if (!DeviceIoControl(h, FSCTL_SET_REPARSE_POINT, buf, buf.Length, null, 0, out ret, IntPtr.Zero))
                throw new Exception("SET fail " + Marshal.GetLastWin32Error());
        } finally { CloseHandle(h); }
    }

    static void ParseData(byte[] data, out int version, out string pkg, out string entry, out string target, out string tail) {
        if (data.Length < 4) throw new Exception("reparse data too short (" + data.Length + " bytes); not an AppExecLink?");
        version = BitConverter.ToInt32(data, 0);
        int pos = 4;
        pkg = ReadW(data, ref pos);
        entry = ReadW(data, ref pos);
        target = ReadW(data, ref pos);
        tail = ReadW(data, ref pos);
    }
    static string ReadW(byte[] data, ref int pos) {
        int start = pos;
        while (pos + 1 < data.Length) {
            if (data[pos] == 0 && data[pos + 1] == 0) { string s = Encoding.Unicode.GetString(data, start, pos - start); pos += 2; return s; }
            pos += 2;
        }
        return "<unterminated>";
    }

    static void Usage() {
        Console.WriteLine("usage: applink dump|backup|set|restore|rawset|rawfile ... (see header of applink.cs)");
    }

    static int Main(string[] args) {
        try { return Run(args); }
        catch (Exception ex) { Console.WriteLine("ERROR " + ex.GetType().FullName + ": " + ex.Message); return 1; }
    }
    static int Run(string[] args) {
        Console.OutputEncoding = Encoding.UTF8;
        if (args.Length < 2) { Usage(); return 1; }
        string mode = args[0], path = args[1];
        if (mode == "rawset") {
            if (args.Length < 5) { Usage(); return 1; }
            byte[] nd = Concat(BitConverter.GetBytes(3), WStr(args[2]), WStr(args[3]), WStr(args[4]), WStr("0"));
            Console.WriteLine("rawset dlen=" + nd.Length + " target=" + args[4]);
            SetReparse(path, nd);
            Console.WriteLine("RAW SET OK");
            return 0;
        }
        if (mode == "rawfile") {
            if (args.Length < 3) { Usage(); return 1; }
            byte[] saved = File.ReadAllBytes(args[2]);
            byte[] savedData = new byte[BitConverter.ToUInt16(saved, 4)];
            Array.Copy(saved, 8, savedData, 0, savedData.Length);
            Console.WriteLine("rawfile dlen=" + savedData.Length);
            SetReparse(path, savedData);
            Console.WriteLine("RAW RESTORE OK");
            return 0;
        }
        byte[] raw = GetReparse(path);
        uint tag = BitConverter.ToUInt32(raw, 0);
        int dlen = BitConverter.ToUInt16(raw, 4);
        byte[] data = new byte[dlen];
        Array.Copy(raw, 8, data, 0, dlen);
        Console.WriteLine("file   : " + path);
        Console.WriteLine("tag    : 0x" + tag.ToString("X") + " dlen=" + dlen);
        if (tag != IO_REPARSE_TAG_APPEXECLINK) { Console.WriteLine("not an AppExecLink reparse point"); return 1; }
        int ver; string pkg, entry, target, tail;
        ParseData(data, out ver, out pkg, out entry, out target, out tail);
        Console.WriteLine("version: " + ver);
        Console.WriteLine("pkgid  : " + pkg);
        Console.WriteLine("entry  : " + entry);
        Console.WriteLine("target : " + target);
        Console.WriteLine("tail   : '" + tail + "'");
        if (mode == "dump") return 0;
        if (mode == "backup") {
            if (args.Length < 3) { Usage(); return 1; }
            File.WriteAllBytes(args[2], raw);
            Console.WriteLine("backup written to " + args[2]);
            return 0;
        }
        if (mode == "set") {
            if (args.Length < 3) { Usage(); return 1; }
            string newTarget = args[2];
            byte[] newData = Concat(BitConverter.GetBytes(ver), WStr(pkg), WStr(entry), WStr(newTarget), WStr(tail));
            Console.WriteLine("new dlen=" + newData.Length + " newTarget=" + newTarget);
            SetReparse(path, newData);
            Console.WriteLine("SET OK");
            return 0;
        }
        if (mode == "restore") {
            if (args.Length < 3) { Usage(); return 1; }
            byte[] saved = File.ReadAllBytes(args[2]);
            byte[] savedData = new byte[BitConverter.ToUInt16(saved, 4)];
            Array.Copy(saved, 8, savedData, 0, savedData.Length);
            SetReparse(path, savedData);
            Console.WriteLine("RESTORE OK");
            return 0;
        }
        Usage();
        return 1;
    }
}
