using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Xml;

// Never load a DLL from the folder the app was started in (often Downloads).
[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]

public static class Archives
{
    public static readonly Route[] Routes = {
        new Route { From = new[] {"zip","7z","rar","tar","tgz","tbz2","txz","bz2","zst","cab","iso","jar"},
                    To = new[] {"folder","zip","7z","tar","tar.gz","tar.xz"}, Run = Convert },
        new Route { From = new[] {"gz"}, To = new[] {"folder","zip","7z","tar","tar.xz"}, Run = Convert },
        new Route { From = new[] {"xz"}, To = new[] {"folder","zip","7z","tar","tar.gz"}, Run = Convert },
        new Route { From = new[] {"json"}, To = new[] {"csv","xml","yaml"}, Run = DataFiles.Convert },
        new Route { From = new[] {"csv","tsv"}, To = new[] {"csv","tsv","json","xml"}, Run = DataFiles.Convert },
        new Route { From = new[] {"xml"}, To = new[] {"json"}, Run = DataFiles.Convert },
    };

    static void Convert(Job job)
    {
        bool toFolder = job.To == "folder", done = false;
        var dir = toFolder ? job.OutDir : Path.Combine(job.Dir, "files");
        dir = dir.StartsWith(@"\\") ? @"\\?\UNC" + dir.Substring(1) : @"\\?\" + dir;   // no 260-character limit
        try
        {
            Directory.CreateDirectory(dir);
            // Names without a declared encoding are UTF-8 (Mac, Linux) or one of the old Windows code pages.
            if (!Extract(job, dir, toFolder ? 1 : 0.3, "UTF-8"))
            {
                Job.DeleteDir(dir);
                Directory.CreateDirectory(dir);
                var windows = CultureInfo.InstalledUICulture.TextInfo;
                if (!Extract(job, dir, toFolder ? 1 : 0.3, "CP" + (job.From == "cab" ? windows.ANSICodePage : windows.OEMCodePage)))
                    throw new FriendlyException("This archive has file names that Windows can't read.");
            }
            if (!Directory.EnumerateFileSystemEntries(dir).Any()) throw new FriendlyException("This archive has no files in it.");
            if (!toFolder) Pack(job, dir);
            KeepDownloadMark(job, toFolder ? Directory.GetFiles(dir, "*", SearchOption.AllDirectories) : new[] { job.OutPath });
            done = true;
        }
        finally { if (!done || !toFolder) Job.DeleteDir(dir); }
    }

    // Files from a downloaded archive keep Windows' "came from the internet" mark, so SmartScreen still checks them.
    internal static void KeepDownloadMark(Job job, string[] files)
    {
        const string Stream = ":Zone.Identifier";   // .NET's own file methods refuse stream names
        byte[] mark;
        using (var h = CreateFile(job.InPath + Stream, 0x80000000, 1, IntPtr.Zero, 3, 0, IntPtr.Zero))
        {
            if (h.IsInvalid) return;   // not downloaded
            using (var f = new FileStream(h, FileAccess.Read)) { mark = new byte[f.Length]; f.Read(mark, 0, mark.Length); }
        }
        foreach (var file in files)
        {
            var time = File.GetLastWriteTimeUtc(file);
            using (var h = CreateFile(file + Stream, 0x40000000, 0, IntPtr.Zero, 2, 0, IntPtr.Zero))
            {
                if (h.IsInvalid) return;   // FAT and exFAT drives have no streams
                using (var f = new FileStream(h, FileAccess.Write)) f.Write(mark, 0, mark.Length);
            }
            File.SetLastWriteTimeUtc(file, time);
        }
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "CreateFileW")]
    internal static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFile(string path, uint access, uint share, IntPtr security, uint mode, uint flags, IntPtr template);

    // False if a file name isn't in the given encoding.
    static bool Extract(Job job, string dir, double share, string charset)
    {
        var a = Lib.archive_read_new();
        try
        {
            // Named one by one: "all formats" includes mtree, which accepts almost any text file.
            Lib.archive_read_support_filter_gzip(a);
            Lib.archive_read_support_filter_bzip2(a);
            Lib.archive_read_support_filter_xz(a);
            Lib.archive_read_support_filter_zstd(a);
            Lib.archive_read_support_format_tar(a);
            bool single = new[] {"gz","bz2","xz","zst"}.Contains(job.From);   // may be one compressed file, not a tar
            if (single) Lib.archive_read_support_format_raw(a);
            else
            {
                Lib.archive_read_support_format_zip(a);
                Lib.archive_read_support_format_7zip(a);
                Lib.archive_read_support_format_rar(a);
                Lib.archive_read_support_format_rar5(a);
                Lib.archive_read_support_format_cab(a);
                Lib.archive_read_support_format_iso9660(a);
            }
            Lib.archive_read_set_options(a, "hdrcharset=" + charset);
            if (Lib.archive_read_open_filename_w(a, job.InPath, (IntPtr)65536) < Lib.Warn) throw Bad(a, job);

            var files = new Dictionary<string, string>();                 // name in the archive -> path on disk
            var folders = new Dictionary<string, string>();
            var symlinks = new List<KeyValuePair<string, string>>();      // name -> target
            double size = new FileInfo(job.InPath).Length;
            var buf = new byte[1 << 16];
            IntPtr e;
            int r;
            while ((r = Lib.archive_read_next_header(a, out e)) != Lib.Eof)
            {
                job.Cancel.ThrowIfCancellationRequested();
                if (r != 0 && r != Lib.Warn) throw Bad(a, job);
                if (Lib.archive_entry_is_encrypted(e) != 0) throw Locked(null);

                bool raw = Lib.archive_format(a) == Lib.FormatRaw;
                if (raw && Lib.archive_filter_code(a, 0) == 0) throw Bad(a, job);   // not compressed at all
                var stored = Marshal.PtrToStringUni(Lib.archive_entry_pathname_w(e));
                if (stored == null) return false;
                var name = raw ? Path.GetFileNameWithoutExtension(job.Source) : Clean(stored);
                if (name == "") continue;   // "./"

                int type = Lib.archive_entry_filetype(e);
                if (type == Lib.Dir) { Folder(folders, dir, name); continue; }

                // Links are never created: they could point anywhere on the PC. Files they stand for are copied.
                if (type == Lib.Symlink)
                {
                    symlinks.Add(new KeyValuePair<string, string>(name, Marshal.PtrToStringUni(Lib.archive_entry_symlink_w(e)) ?? ""));
                    continue;
                }
                var hard = Marshal.PtrToStringUni(Lib.archive_entry_hardlink_w(e));
                if (hard != null && Lib.archive_entry_size(e) == 0)
                {
                    string target;
                    if (files.TryGetValue(Clean(hard), out target) && Clean(hard) != name) File.Copy(target, Place(files, folders, dir, name), true);
                    continue;
                }
                if (type != Lib.File && hard == null) continue;   // devices, pipes

                var path = Place(files, folders, dir, name);
                using (var f = File.Create(path))
                    for (;;)
                    {
                        job.Cancel.ThrowIfCancellationRequested();
                        int n = (int)Lib.archive_read_data(a, buf, (IntPtr)buf.Length);
                        if (n < 0) throw Bad(a, job);
                        if (n == 0) break;
                        f.Write(buf, 0, n);
                        job.OnProgress(Math.Min(1, Lib.archive_filter_bytes(a, -1) / size) * share);
                    }
                long time = Lib.archive_entry_mtime(e);
                if (time > 0 && time < 4000000000) File.SetLastWriteTimeUtc(path, Epoch.AddSeconds(time));
            }

            if (Lib.archive_filter_code(a, 0) == 1) CheckGzip(job);

            // A link can point to another link, so go round until nothing new turns up.
            while (symlinks.RemoveAll(link =>
            {
                string target;
                if (!files.TryGetValue(Resolve(link.Key, link.Value), out target)) return false;
                if (!files.ContainsKey(link.Key)) File.Copy(target, Place(files, folders, dir, link.Key));
                return true;
            }) > 0) job.Cancel.ThrowIfCancellationRequested();

            if (job.From == "iso" && files.Count == 1 && new FileInfo(files.Values.First()).Length < 4096 && File.ReadAllText(files.Values.First()).Contains("UDF"))
                throw new FriendlyException("This disc image uses the UDF format, which FileEasy can't read. Double-click it to open it in Windows, then copy the files.");
            return true;
        }
        finally { Lib.archive_read_free(a); }
    }

    // libarchive ignores gzip's checksum, so damaged data would come out looking fine. .NET checks it.
    // It stops after the first part, though, and a file can be several joined together (logs, bgzip).
    static void CheckGzip(Job job)
    {
        var buf = new byte[1 << 16];
        using (var f = File.OpenRead(job.InPath))
            for (long start = 0; start >= 0; )
            {
                f.Position = start;
                uint size = 0;
                try
                {
                    using (var z = new GZipStream(f, CompressionMode.Decompress, true))
                        for (int n; (n = z.Read(buf, 0, buf.Length)) > 0; size += (uint)n) job.Cancel.ThrowIfCancellationRequested();
                }
                catch (InvalidDataException e) { throw Damaged(job, e.Message); }
                start = NextGzip(job, f, start + 10, size, buf);
            }
    }

    // A part ends with the size of its contents, and the next one starts with 1F 8B 08. -1 if there is none.
    static long NextGzip(Job job, Stream f, long from, uint size, byte[] buf)
    {
        ulong want = 0x1F8B08, last = 0;
        for (int i = 0; i < 4; i++) want |= (ulong)(byte)(size >> 8 * i) << 48 - 8 * i;
        f.Position = from;
        for (int n; (n = f.Read(buf, 0, buf.Length)) > 0; from += n)
        {
            job.Cancel.ThrowIfCancellationRequested();
            for (int i = 0; i < n; i++)
                if ((last = (last << 8 | buf[i]) & 0xFFFFFFFFFFFFFF) == want) return from + i - 2;
        }
        return -1;
    }

    static readonly DateTime Epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
    internal static readonly Regex Device = new Regex(@"^(con|prn|aux|nul|conin\$|conout\$|com[0-9\u00B9\u00B2\u00B3]|lpt[0-9\u00B9\u00B2\u00B3])\s*(\.|$)", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    // An archive name as a relative Windows path that can't leave the output folder.
    static string Clean(string name)
    {
        var parts = Regex.Replace(name, @"^[/\\]*([A-Za-z]:)?", "").Split('/', '\\').Where(p => p != "" && p != ".").ToArray();
        for (int i = 0; i < parts.Length; i++)
        {
            if (parts[i].Trim() == "..") throw new FriendlyException("This archive tries to put files outside its own folder, so it was not opened. It may be malicious.");
            var p = new string(parts[i].Select(c => c < 32 || "<>:\"|?*".IndexOf(c) >= 0 ? '_' : c).ToArray()).TrimEnd('.', ' ');
            parts[i] = p == "" ? "_" : Device.IsMatch(p) ? "_" + p : p;
        }
        return string.Join("\\", parts);
    }

    // Where a file goes. Names that differ only in upper/lower case are different files elsewhere, so keep both.
    static string Place(Dictionary<string, string> files, Dictionary<string, string> folders, string dir, string name)
    {
        string path;
        if (files.TryGetValue(name, out path)) return path;   // same name again: the later one replaces it, like tar
        int cut = name.LastIndexOf('\\');
        if (cut >= 0) dir = Folder(folders, dir, name.Substring(0, cut));
        var leaf = name.Substring(cut + 1);
        path = Path.Combine(dir, leaf);
        for (int i = 1; File.Exists(path) || Directory.Exists(path); i++)
            path = Path.Combine(dir, Path.GetFileNameWithoutExtension(leaf) + " (" + i + ")" + Path.GetExtension(leaf));
        return files[name] = path;
    }

    // Where a folder goes, created if needed. It gets another name if there is a file in its place ("photos" and "Photos/b.txt").
    static string Folder(Dictionary<string, string> folders, string dir, string name)
    {
        string path;
        if (folders.TryGetValue(name, out path)) return path;
        var key = "";
        foreach (var part in name.Split('\\'))
        {
            key += (key == "" ? "" : "\\") + part;
            if (!folders.TryGetValue(key, out path))
            {
                path = Path.Combine(dir, part);
                for (int i = 1; File.Exists(path) || i > 1 && Directory.Exists(path); i++) path = Path.Combine(dir, part + " (" + i + ")");
                Directory.CreateDirectory(path);
                folders[key] = path;
            }
            dir = path;
        }
        return dir;
    }

    static string Resolve(string link, string target)
    {
        var at = new List<string>(link.Split('\\'));
        at.RemoveAt(at.Count - 1);
        foreach (var p in target.Split('/', '\\'))
            if (p == "..") { if (at.Count == 0) return ""; at.RemoveAt(at.Count - 1); }
            else if (p != "" && p != ".") at.Add(p);
        return string.Join("\\", at);
    }

    static void Pack(Job job, string dir)
    {
        var a = Lib.archive_write_new();
        try
        {
            if (Lib.archive_write_set_format_filter_by_ext(a, job.Out) < 0) throw WriteFailed(a);
            if (job.To == "zip") Lib.archive_write_set_options(a, "zip:hdrcharset=UTF-8");
            if (job.To == "7z") Lib.archive_write_set_options(a, "7zip:compression-level=3");   // same size, 3x faster than the default
            if (job.To == "tar.xz") Lib.archive_write_set_options(a, "xz:threads=0");
            if (Lib.archive_write_open_filename_w(a, job.OutPath) < 0) throw WriteFailed(a);
            var items = new DirectoryInfo(dir).GetFileSystemInfos("*", SearchOption.AllDirectories);
            double total = Math.Max(1, items.OfType<FileInfo>().Sum(f => f.Length)), sent = 0;
            var buf = new byte[1 << 16];
            foreach (var item in items)
            {
                job.Cancel.ThrowIfCancellationRequested();
                var file = item as FileInfo;
                var e = Lib.archive_entry_new();
                try
                {
                    Lib.archive_entry_copy_pathname_w(e, item.FullName.Substring(dir.Length + 1).Replace('\\', '/'));
                    Lib.archive_entry_set_filetype(e, file == null ? Lib.Dir : Lib.File);
                    Lib.archive_entry_set_perm(e, (ushort)(file == null ? 0x1ED : 0x1A4));   // 755, 644
                    Lib.archive_entry_set_mtime(e, (long)(item.LastWriteTimeUtc - Epoch).TotalSeconds, 0);
                    if (file != null) Lib.archive_entry_set_size(e, file.Length);
                    if (Lib.archive_write_header(a, e) < 0) throw WriteFailed(a);
                }
                finally { Lib.archive_entry_free(e); }
                if (file == null) continue;
                using (var f = file.OpenRead())
                    for (int n; (n = f.Read(buf, 0, buf.Length)) > 0; )
                    {
                        job.Cancel.ThrowIfCancellationRequested();
                        if ((long)Lib.archive_write_data(a, buf, (IntPtr)n) != n) throw WriteFailed(a);
                        job.OnProgress(0.3 + 0.7 * (sent += n) / total);
                    }
            }
            if (Lib.archive_write_close(a) < 0) throw WriteFailed(a);
        }
        finally { Lib.archive_write_free(a); }
    }

    static Exception Bad(IntPtr a, Job job)
    {
        var why = Marshal.PtrToStringAnsi(Lib.archive_error_string(a));
        // Asking about encryption before a format was recognised crashes the library.
        if (Lib.archive_format(a) != 0 && Lib.archive_read_has_encrypted_entries(a) > 0 || Regex.IsMatch(why ?? "", "encrypt|passphrase|crypto", RegexOptions.IgnoreCase)) return Locked(why);
        return Damaged(job, why);
    }

    static Exception Damaged(Job job, string why)
    {
        return new FriendlyException("This file is damaged, isn't really a " + job.From.ToUpperInvariant() + " file, or uses a feature FileEasy can't read (such as an archive split into parts).", why);
    }

    static Exception Locked(string why)
    {
        return new FriendlyException("This archive is protected with a password, so FileEasy can't open it.", why);
    }

    static Exception WriteFailed(IntPtr a)
    {
        return new FriendlyException("The new archive couldn't be written. The disk may be full.", Marshal.PtrToStringAnsi(Lib.archive_error_string(a)));
    }

    /// <summary>libarchive as shipped with Windows: the library inside tar.exe. tar.exe itself crashes on names outside the system code page.</summary>
    static class Lib
    {
        const string Dll = "archiveint.dll";
        public const int Eof = 1, Warn = -20, FormatRaw = 0x90000, Dir = 0x4000, File = 0x8000, Symlink = 0xA000;

        [DllImport(Dll)] public static extern IntPtr archive_read_new();
        [DllImport(Dll)] public static extern int archive_read_support_filter_gzip(IntPtr a);
        [DllImport(Dll)] public static extern int archive_read_support_filter_bzip2(IntPtr a);
        [DllImport(Dll)] public static extern int archive_read_support_filter_xz(IntPtr a);
        [DllImport(Dll)] public static extern int archive_read_support_filter_zstd(IntPtr a);
        [DllImport(Dll)] public static extern int archive_read_support_format_tar(IntPtr a);
        [DllImport(Dll)] public static extern int archive_read_support_format_raw(IntPtr a);
        [DllImport(Dll)] public static extern int archive_read_support_format_zip(IntPtr a);
        [DllImport(Dll)] public static extern int archive_read_support_format_7zip(IntPtr a);
        [DllImport(Dll)] public static extern int archive_read_support_format_rar(IntPtr a);
        [DllImport(Dll)] public static extern int archive_read_support_format_rar5(IntPtr a);
        [DllImport(Dll)] public static extern int archive_read_support_format_cab(IntPtr a);
        [DllImport(Dll)] public static extern int archive_read_support_format_iso9660(IntPtr a);
        [DllImport(Dll)] public static extern int archive_read_set_options(IntPtr a, string options);
        [DllImport(Dll, CharSet = CharSet.Unicode)] public static extern int archive_read_open_filename_w(IntPtr a, string path, IntPtr block);
        [DllImport(Dll)] public static extern int archive_read_next_header(IntPtr a, out IntPtr entry);
        [DllImport(Dll)] public static extern IntPtr archive_read_data(IntPtr a, [Out] byte[] buf, IntPtr size);
        [DllImport(Dll)] public static extern int archive_read_has_encrypted_entries(IntPtr a);
        [DllImport(Dll)] public static extern int archive_read_free(IntPtr a);
        [DllImport(Dll)] public static extern int archive_format(IntPtr a);
        [DllImport(Dll)] public static extern int archive_filter_code(IntPtr a, int n);
        [DllImport(Dll)] public static extern long archive_filter_bytes(IntPtr a, int n);
        [DllImport(Dll)] public static extern IntPtr archive_error_string(IntPtr a);

        [DllImport(Dll)] public static extern IntPtr archive_entry_pathname_w(IntPtr e);
        [DllImport(Dll)] public static extern IntPtr archive_entry_symlink_w(IntPtr e);
        [DllImport(Dll)] public static extern IntPtr archive_entry_hardlink_w(IntPtr e);
        [DllImport(Dll)] public static extern ushort archive_entry_filetype(IntPtr e);
        [DllImport(Dll)] public static extern long archive_entry_size(IntPtr e);
        [DllImport(Dll)] public static extern long archive_entry_mtime(IntPtr e);
        [DllImport(Dll)] public static extern int archive_entry_is_encrypted(IntPtr e);

        [DllImport(Dll)] public static extern IntPtr archive_write_new();
        [DllImport(Dll)] public static extern int archive_write_set_format_filter_by_ext(IntPtr a, string name);
        [DllImport(Dll)] public static extern int archive_write_set_options(IntPtr a, string options);
        [DllImport(Dll, CharSet = CharSet.Unicode)] public static extern int archive_write_open_filename_w(IntPtr a, string path);
        [DllImport(Dll)] public static extern int archive_write_header(IntPtr a, IntPtr entry);
        [DllImport(Dll)] public static extern IntPtr archive_write_data(IntPtr a, byte[] buf, IntPtr size);
        [DllImport(Dll)] public static extern int archive_write_close(IntPtr a);
        [DllImport(Dll)] public static extern int archive_write_free(IntPtr a);
        [DllImport(Dll)] public static extern IntPtr archive_entry_new();
        [DllImport(Dll)] public static extern void archive_entry_free(IntPtr e);
        [DllImport(Dll, CharSet = CharSet.Unicode)] public static extern void archive_entry_copy_pathname_w(IntPtr e, string name);
        [DllImport(Dll)] public static extern void archive_entry_set_filetype(IntPtr e, int type);
        [DllImport(Dll)] public static extern void archive_entry_set_perm(IntPtr e, ushort mode);
        [DllImport(Dll)] public static extern void archive_entry_set_mtime(IntPtr e, long seconds, int nanoseconds);
        [DllImport(Dll)] public static extern void archive_entry_set_size(IntPtr e, long size);
    }
}

/// <summary>
/// JSON, XML, CSV and TSV. Values stay the exact text they were (1.10, 007, 12345678901234567890).
/// A value is a Fields (object), List&lt;object&gt; (array), string, or Literal (number, true, false, null).
/// </summary>
static class DataFiles
{
    const int MaxDepth = 200;

    class Fields : List<KeyValuePair<string, object>>
    {
        public void Add(string key, object value) { Add(new KeyValuePair<string, object>(key, value)); }
    }
    class Literal { public string Text; }

    public static void Convert(Job job)
    {
        try
        {
            if (job.From == "xml") { Save(job, ToJson(LoadXml(job))); return; }
            var text = Decode(File.ReadAllBytes(job.InPath));
            if (job.From == "json")
            {
                var value = new JsonReader { S = text, Job = job }.Read();
                if (job.To == "csv") Save(job, WriteTable(Tabulate(value), ','));
                else if (job.To == "xml") SaveXml(job, "root", value);
                else { var sb = new StringBuilder(); Yaml(sb, value, 0, false); Save(job, sb.ToString()); }
                return;
            }
            var table = ReadTable(job, text);
            if (table.Count == 0) throw new FriendlyException("This file is empty.");
            if (job.To == "json") Save(job, ToJson(Records(table)));
            else if (job.To == "xml") SaveXml(job, "rows", Records(table));
            else Save(job, WriteTable(table, job.To == "tsv" ? '\t' : ','));
        }
        catch (OutOfMemoryException) { throw new FriendlyException("This file is too big to convert."); }
    }

    static string Decode(byte[] b)
    {
        // Not a StreamReader: it silently drops an incomplete last character instead of failing.
        if (b.Length > 1 && b[0] == 0xFF && b[1] == 0xFE) return Encoding.Unicode.GetString(b, 2, b.Length - 2);
        if (b.Length > 1 && b[0] == 0xFE && b[1] == 0xFF) return Encoding.BigEndianUnicode.GetString(b, 2, b.Length - 2);
        int skip = b.Length > 2 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF ? 3 : 0;
        try { return new UTF8Encoding(false, true).GetString(b, skip, b.Length - skip); }
        catch (DecoderFallbackException) { return Encoding.Default.GetString(b); }
    }

    // Excel needs the byte order mark to see that a CSV is UTF-8; JSON and YAML readers don't want one.
    static void Save(Job job, string text) { File.WriteAllText(job.OutPath, text, new UTF8Encoding(job.To == "csv" || job.To == "tsv")); }

    class JsonReader
    {
        public string S;
        public Job Job;
        int i;

        public object Read()
        {
            var v = Value(0);
            Space();
            if (i < S.Length) throw Bad();
            return v;
        }

        Exception Bad()
        {
            return new FriendlyException("This isn't valid JSON. The problem is on line " + (S.Take(i).Count(c => c == '\n') + 1) + ".");
        }

        void Space() { while (i < S.Length && " \t\r\n".IndexOf(S[i]) >= 0) i++; }
        bool Next(char c) { Space(); if (i < S.Length && S[i] == c) { i++; return true; } return false; }
        void Need(char c) { if (!Next(c)) throw Bad(); }

        static readonly Regex Word = new Regex(@"\G(-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?|true|false|null)(?![\w.+-])");

        object Value(int depth)
        {
            Job.Cancel.ThrowIfCancellationRequested();
            if (depth > MaxDepth) throw new FriendlyException("This file is nested too deeply to convert.");
            if (Next('{'))
            {
                var o = new Fields();
                var seen = new Dictionary<string, int>();
                if (Next('}')) return o;
                do
                {
                    Space();
                    var key = Str();
                    Need(':');
                    var pair = new KeyValuePair<string, object>(key, Value(depth + 1));
                    int at;
                    if (seen.TryGetValue(key, out at)) o[at] = pair;   // repeated key: the last one counts, as in browsers
                    else { seen[key] = o.Count; o.Add(pair); }
                } while (Next(','));
                Need('}');
                return o;
            }
            if (Next('['))
            {
                var list = new List<object>();
                if (Next(']')) return list;
                do list.Add(Value(depth + 1)); while (Next(','));
                Need(']');
                return list;
            }
            if (i < S.Length && S[i] == '"') return Str();
            var m = Word.Match(S, i);
            if (!m.Success) throw Bad();
            i += m.Length;
            return new Literal { Text = m.Value };
        }

        string Str()
        {
            if (i >= S.Length || S[i] != '"') throw Bad();
            var sb = new StringBuilder();
            for (i++; i < S.Length && S[i] >= ' '; i++)
            {
                if (S[i] == '"') { i++; return sb.ToString(); }
                if (S[i] != '\\') { sb.Append(S[i]); continue; }
                if (++i >= S.Length) break;
                int k = "\"\\/bfnrt".IndexOf(S[i]);
                ushort code;
                if (k >= 0) sb.Append("\"\\/\b\f\n\r\t"[k]);
                else if (S[i] == 'u' && i + 4 < S.Length && ushort.TryParse(S.Substring(i + 1, 4), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out code)) { sb.Append((char)code); i += 4; }
                else break;
            }
            throw Bad();
        }
    }

    static string ToJson(object v) { var sb = new StringBuilder(); Json(sb, v, 0); return sb.Append("\n").ToString(); }

    // indent < 0 writes everything on one line.
    static void Json(StringBuilder sb, object v, int indent)
    {
        var o = v as Fields;
        var list = v as List<object>;
        if (o == null && list == null) { Scalar(sb, v); return; }
        int n = o != null ? o.Count : list.Count, inner = indent < 0 ? -1 : indent + 2;
        sb.Append(o != null ? '{' : '[');
        for (int i = 0; i < n; i++)
        {
            if (i > 0) sb.Append(',');
            if (indent >= 0) sb.Append('\n').Append(' ', inner);
            if (o != null) { Quoted(sb, o[i].Key); sb.Append(indent < 0 ? ":" : ": "); }
            Json(sb, o != null ? o[i].Value : list[i], inner);
        }
        if (n > 0 && indent >= 0) sb.Append('\n').Append(' ', indent);
        sb.Append(o != null ? '}' : ']');
    }

    static void Scalar(StringBuilder sb, object v)
    {
        var lit = v as Literal;
        if (lit != null) sb.Append(lit.Text); else Quoted(sb, (string)v);
    }

    static void Quoted(StringBuilder sb, string s)
    {
        sb.Append('"');
        for (int i = 0; i < s.Length; i++)
        {
            char c = s[i];
            int k = "\"\\\n\r\t".IndexOf(c);
            if (k >= 0) sb.Append('\\').Append("\"\\nrt"[k]);
            else if (char.IsHighSurrogate(c) && i + 1 < s.Length && char.IsLowSurrogate(s[i + 1])) sb.Append(c).Append(s[++i]);
            else if (char.IsControl(c) || char.IsSurrogate(c) || c == 0x2028 || c == 0x2029 || c >= 0xFFFE || c == 0xFEFF) sb.Append("\\u").Append(((int)c).ToString("x4"));
            else sb.Append(c);
        }
        sb.Append('"');
    }

    // Anything YAML could take for a number, date, yes/no or syntax is quoted.
    static readonly Regex PlainYaml = new Regex(@"^(?!(true|false|null|yes|no|on|off|y|n)\z)[A-Za-z][A-Za-z0-9_-]*\z", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    static void Yaml(StringBuilder sb, object v, int indent, bool inList)
    {
        var o = v as Fields;
        var list = v as List<object>;
        int n = o != null ? o.Count : list != null ? list.Count : 0;
        if (n == 0)
        {
            var s = v as string;
            if (o != null) sb.Append("{}"); else if (list != null) sb.Append("[]");
            else if (s != null && PlainYaml.IsMatch(s)) sb.Append(s);
            else Scalar(sb, v);
            sb.Append('\n');
            return;
        }
        for (int i = 0; i < n; i++)
        {
            if (i > 0 || !inList) sb.Append(' ', indent);
            if (o != null)
            {
                if (PlainYaml.IsMatch(o[i].Key)) sb.Append(o[i].Key); else Quoted(sb, o[i].Key);
                sb.Append(':');
            }
            else sb.Append("- ");
            var child = o != null ? o[i].Value : list[i];
            bool nested = child is Fields && ((Fields)child).Count > 0 || child is List<object> && ((List<object>)child).Count > 0;
            if (o != null) sb.Append(nested ? "\n" : " ");
            Yaml(sb, child, indent + 2, o == null);
        }
    }

    static object LoadXml(Job job)
    {
        var doc = new XmlDocument { XmlResolver = null, PreserveWhitespace = true };
        try
        {
            using (var f = File.OpenRead(job.InPath))
            using (var r = XmlReader.Create(f, new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null })) doc.Load(r);
        }
        catch (XmlException e)
        {
            if (e.Message.Contains("DTD")) throw new FriendlyException("This XML file has a DOCTYPE section, which FileEasy doesn't open for safety reasons.");
            throw new FriendlyException("This isn't valid XML. The problem is on line " + Math.Max(1, e.LineNumber) + ".", e.Message);
        }
        return new Fields { { Name(doc.DocumentElement), FromXml(job, doc.DocumentElement, 0) } };
    }

    static string Name(XmlNode n) { return XmlConvert.DecodeName(n.Name); }

    // Attributes become "@name", text next to them "#text", repeated elements an array.
    static object FromXml(Job job, XmlElement e, int depth)
    {
        job.Cancel.ThrowIfCancellationRequested();
        if (depth > MaxDepth) throw new FriendlyException("This file is nested too deeply to convert.");
        var o = new Fields();
        foreach (XmlAttribute a in e.Attributes) o.Add("@" + Name(a), a.Value);
        var at = new Dictionary<string, int>();
        var repeated = new HashSet<string>();
        var text = new StringBuilder();
        foreach (XmlNode n in e.ChildNodes)
        {
            var child = n as XmlElement;
            if (child == null) { if (n is XmlCharacterData && !(n is XmlComment)) text.Append(n.Value); continue; }
            var name = Name(child);
            var value = FromXml(job, child, depth + 1);
            int i;
            if (!at.TryGetValue(name, out i)) { at[name] = o.Count; o.Add(name, value); }
            else if (repeated.Add(name)) o[i] = new KeyValuePair<string, object>(name, new List<object> { o[i].Value, value });
            else ((List<object>)o[i].Value).Add(value);
        }
        if (o.Count == 0) return text.ToString();
        if (text.ToString().Trim() != "") o.Add("#text", text.ToString());
        return o;
    }

    static void SaveXml(Job job, string root, object v)
    {
        using (var w = XmlWriter.Create(job.OutPath, new XmlWriterSettings { Indent = true, Encoding = new UTF8Encoding(false), NewLineHandling = NewLineHandling.Entitize }))
            WriteXml(w, root, v, root == "rows" ? "row" : "item");
    }

    static void WriteXml(XmlWriter w, string name, object v, string item)
    {
        w.WriteStartElement(name == "" ? "_" : XmlConvert.EncodeLocalName(name));
        var o = v as Fields;
        var list = v as List<object>;
        var lit = v as Literal;
        if (o != null) foreach (var p in o) WriteXml(w, p.Key, p.Value, "item");
        else if (list != null) foreach (var x in list) WriteXml(w, item, x, "item");
        else if (lit == null) w.WriteString(XmlSafe((string)v));
        else if (lit.Text != "null") w.WriteString(lit.Text);
        w.WriteEndElement();
    }

    static string XmlSafe(string s)
    {
        var sb = new StringBuilder(s.Length);
        for (int i = 0; i < s.Length; i++)
            if (i + 1 < s.Length && char.IsSurrogatePair(s[i], s[i + 1])) sb.Append(s[i]).Append(s[++i]);
            else sb.Append(XmlConvert.IsXmlChar(s[i]) ? s[i] : '\uFFFD');
        return sb.ToString();
    }

    /// <summary>The cells of a CSV or TSV file.</summary>
    public static List<List<string>> ReadTable(Job job, string s)
    {
        var hint = Regex.Match(s, @"\Asep=([^\r\n""])(\r?\n|\r|\z)", RegexOptions.IgnoreCase);   // Excel's way to name the separator
        if (hint.Success) return Cells(job, s.Substring(hint.Length), hint.Groups[1].Value[0], false);
        if (job.From == "tsv")
        {
            var table = Cells(job, s, '\t', true);
            if (!table.Any(r => r.Any(c => c.IndexOfAny(new[] { '\t', '\r', '\n' }) >= 0))) return table;
            // A quoted value covers several cells or rows. If they line up better without it, the quotes were text (5" and 6").
            var plain = Regex.Split(s.TrimEnd('\r', '\n'), "\r\n|\r|\n").Select(l => l.Split('\t').ToList()).ToList();
            return plain[0].Count > 1 && plain.All(r => r.Count == plain[0].Count) ? plain : table;
        }
        // The separator is whichever is most common in the first line, outside quotes.
        const string separators = ",;\t|";
        var counts = new int[separators.Length];
        bool q = false;
        foreach (char c in s)
        {
            if (c == '"') q = !q;
            if (q) continue;
            if (c == '\n' || c == '\r') break;
            int k = separators.IndexOf(c);
            if (k >= 0) counts[k]++;
        }
        return Cells(job, s, separators[Array.IndexOf(counts, counts.Max())], false);
    }

    /// <summary>looseQuotes: a quote mark that isn't properly closed is text. Otherwise it means the file is damaged.</summary>
    public static List<List<string>> Cells(Job job, string s, char sep, bool looseQuotes)
    {
        var table = new List<List<string>>();
        var row = new List<string>();
        var cell = new StringBuilder();
        for (int i = 0; i < s.Length; )
        {
            cell.Clear();
            if (s[i] == '"')
            {
                int start = i, next;
                bool closed = false;
                for (i++; i < s.Length && !closed; i++)
                {
                    if (s[i] != '"') cell.Append(s[i]);
                    else if (i + 1 < s.Length && s[i + 1] == '"') { cell.Append('"'); i++; }
                    else closed = true;
                }
                for (next = i; next < s.Length && s[next] == ' '; next++) { }
                if (!closed || next < s.Length && s[next] != sep && s[next] != '\n' && s[next] != '\r')
                {
                    if (looseQuotes) { cell.Clear(); i = start; }
                    // Closed by the stray quote of a later row, it would swallow every row in between.
                    else if (!closed || cell.ToString().IndexOf('\n') >= 0)
                        throw new FriendlyException("This file is damaged: a quoted value that starts on row " + (table.Count + 1) + " never ends.");
                }
            }
            while (i < s.Length && s[i] != sep && s[i] != '\n' && s[i] != '\r') cell.Append(s[i++]);
            row.Add(cell.ToString());
            if (i < s.Length && s[i] == sep) { i++; if (i < s.Length) continue; row.Add(""); }
            else if (i < s.Length) i += s[i] == '\r' && i + 1 < s.Length && s[i + 1] == '\n' ? 2 : 1;
            table.Add(row);
            row = new List<string>();
            job.Cancel.ThrowIfCancellationRequested();
        }
        return table;
    }

    static string WriteTable(List<List<string>> table, char sep)
    {
        var sb = new StringBuilder();
        var special = new[] { sep, '"', '\n', '\r' };
        foreach (var row in table)
        {
            for (int i = 0; i < row.Count; i++)
            {
                if (i > 0) sb.Append(sep);
                if (row[i].IndexOfAny(special) < 0) sb.Append(row[i]);
                else sb.Append('"').Append(row[i].Replace("\"", "\"\"")).Append('"');
            }
            sb.Append("\r\n");
        }
        return sb.ToString();
    }

    static List<object> Records(List<List<string>> table)
    {
        var names = new List<string>();
        var used = new HashSet<string>();
        int width = table.Max(r => r.Count), headed = table[0].Count;
        for (int i = 0; i < width; i++)
        {
            var name = i < headed && table[0][i].Trim() != "" ? table[0][i] : "column" + (i + 1);
            names.Add(Unique(name, used.Contains));
            used.Add(names[i]);
        }
        var rows = new List<object>();
        foreach (var r in table.Skip(1))
        {
            if (headed > 1 && r.Count == 1 && r[0] == "") continue;   // blank line
            var o = new Fields();
            for (int i = 0; i < Math.Max(headed, r.Count); i++) o.Add(names[i], i < r.Count ? r[i] : "");
            rows.Add(o);
        }
        return rows;
    }

    static string Unique(string name, Func<string, bool> taken)
    {
        var s = name;
        for (int i = 2; taken(s); i++) s = name + "_" + i;
        return s;
    }

    static List<List<string>> Tabulate(object v)
    {
        var o = v as Fields;
        // {"items": [{...}, {...}]} means the list.
        if (o != null && o.Count == 1 && o[0].Value is List<object> && ((List<object>)o[0].Value).Any(x => x is Fields)) v = o[0].Value;
        var items = v as List<object> ?? new List<object> { v };
        if (items.Count > 0 && items.All(x => x is List<object>))
            return items.Select(x => ((List<object>)x).Select(Cell).ToList()).ToList();

        var names = new List<string>();
        var column = new Dictionary<string, int>();
        var rows = new List<Dictionary<string, string>>();
        foreach (var item in items)
        {
            var row = new Dictionary<string, string>();
            if (item is Fields && ((Fields)item).Count > 0) Flatten(row, "", (Fields)item); else row["value"] = Cell(item);
            foreach (var k in row.Keys) if (!column.ContainsKey(k)) { column[k] = names.Count; names.Add(k); }
            rows.Add(row);
        }
        if (rows.Count == 0) throw new FriendlyException("There is nothing in this file to put in a table.");
        var table = new List<List<string>> { names };
        foreach (var row in rows) table.Add(names.Select(n => row.ContainsKey(n) ? row[n] : "").ToList());
        return table;
    }

    static void Flatten(Dictionary<string, string> row, string prefix, Fields o)
    {
        foreach (var p in o)
        {
            var child = p.Value as Fields;
            if (child != null && child.Count > 0) Flatten(row, prefix + p.Key + ".", child);
            else row[Unique(prefix + p.Key, row.ContainsKey)] = Cell(p.Value);
        }
    }

    static string Cell(object v)
    {
        if (v is string) return (string)v;
        var lit = v as Literal;
        if (lit != null) return lit.Text == "null" ? "" : lit.Text;
        var sb = new StringBuilder();
        Json(sb, v, -1);
        return sb.ToString();
    }
}
