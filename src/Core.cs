using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Threading;

[assembly: TargetFramework(".NETFramework,Version=v4.8", FrameworkDisplayName = ".NET Framework 4.8")]
[assembly: AssemblyTitle("FileEasy")]
[assembly: AssemblyProduct("FileEasy")]
[assembly: AssemblyVersion("1.1.0.0")]

/// <summary>An error whose message is written for the person using the app.</summary>
public class FriendlyException : Exception
{
    public readonly string Details;
    public FriendlyException(string message, string details = null) : base(message) { Details = details; }
}

/// <summary>"Files of these types can become these types, and here is how."</summary>
public class Route
{
    public string[] From;                 // lower-case extensions, no dot
    public string[] To;                   // target extensions in menu order ("folder" = extract)
    public Action<Job> Run;               // reads job.In, writes job.Out (or fills job.OutDir)
    public Func<bool> Available;          // null = always. Unavailable routes are left out of the menu
}

public static class Formats
{
    public static readonly Route[] All =
        Media.Routes.Concat(Documents.Routes).Concat(Images.Routes).Concat(Archives.Routes).Concat(Compressor.Routes).ToArray();

    static readonly Dictionary<string, string> Aliases = new Dictionary<string, string> {
        {"jpeg","jpg"}, {"jfif","jpg"}, {"tiff","tif"}, {"htm","html"}, {"yml","yaml"}, {"mpeg","mpg"},
        {"markdown","md"}, {"tgz","tar.gz"}, {"tbz2","tar.bz2"}, {"txz","tar.xz"}, {"aif","aiff"}, {"heif","heic"},
    };

    static readonly Dictionary<string, string> Labels = new Dictionary<string, string> {
        {"folder","Extract to folder"}, {"docx","Word (DOCX)"}, {"xlsx","Excel (XLSX)"}, {"pptx","PowerPoint (PPTX)"},
        {"txt","Text (TXT)"}, {"md","Markdown (MD)"}, {"odt","OpenDocument (ODT)"}, {"ods","OpenDocument (ODS)"},
        {"odp","OpenDocument (ODP)"}, {"ico","Icon (ICO)"},
    };

    public static string Canon(string ext)
    {
        string c;
        return Aliases.TryGetValue(ext, out c) ? c : ext;
    }

    public static string Label(string to)
    {
        string l;
        return Labels.TryGetValue(to, out l) ? l : to.ToUpperInvariant();
    }

    static IEnumerable<Route> For(string ext)
    {
        return All.Where(r => r.From.Contains(ext) && (r.Available == null || r.Available()));
    }

    public static string[] Sources() { return All.SelectMany(r => r.From).Distinct().ToArray(); }

    public static string[] Targets(string ext)
    {
        return For(ext).SelectMany(r => r.To).Distinct().Where(t => Canon(t) != Canon(ext) && t != Compressor.Target).ToArray();
    }

    public static Route Find(string ext, string to)
    {
        if (Canon(ext) == Canon(to)) return null;
        return For(ext).FirstOrDefault(r => r.To.Contains(to));
    }
}

/// <summary>One file being converted. Converters only ever see safe names inside a private folder.</summary>
public class Job
{
    public readonly string Source;        // the user's file. Never written to
    public readonly string From, To;
    public string Dir;                    // private work folder, and the working directory of Run()
    public string In;                     // "in.mp4": safe relative name for Source. READ ONLY (may be a hard link)
    public string Out;                    // "out.mkv": write the result here
    public string InPath { get { return Path.Combine(Dir, In); } }
    public string OutPath { get { return Path.Combine(Dir, Out); } }
    public string OutDir                  // for several output files: fill this folder instead of Out
    {
        get { var d = Path.Combine(Dir, "outdir"); Directory.CreateDirectory(d); return d; }
    }

    public CancellationToken Cancel = CancellationToken.None;
    public Action<double> OnProgress = delegate { };   // 0..1, or negative for "unknown"
    public Action<string> OnStatus = delegate { };

    public Job(string source, string to)
    {
        Source = Path.GetFullPath(source);
        From = Path.GetExtension(Source).TrimStart('.').ToLowerInvariant();
        To = to.ToLowerInvariant();
    }

    /// <summary>Converts and returns the path of the new file or folder.</summary>
    public string Execute()
    {
        if (!File.Exists(Source)) throw new FriendlyException("The file no longer exists.");
        var route = Formats.Find(From, To);
        var compress = To == Compressor.Target;
        if (route == null) throw new FriendlyException(compress ? "FileEasy can't compress " + From.ToUpperInvariant() + " files." : "Can't convert " + From.ToUpperInvariant() + " to " + To.ToUpperInvariant() + ".");

        var folder = Path.GetDirectoryName(Source);
        // Work on the same drive as the result, so finishing is an instant rename.
        var tempRoot = Path.GetTempPath();
        if (!SameVolume(tempRoot, folder)) tempRoot = folder;
        Dir = Path.Combine(tempRoot, "~fileeasy-" + Guid.NewGuid().ToString("N").Substring(0, 12));
        try
        {
            try { Directory.CreateDirectory(Dir).Attributes |= FileAttributes.Hidden; }
            catch (UnauthorizedAccessException) { throw new FriendlyException("Windows won't let you save files in this folder. Copy the file somewhere else and try again."); }

            In = "in." + From;
            Out = "out." + (compress ? From : To);
            // A hard link is instant and uses no space. It shares attributes with the original, so read-only files are copied instead.
            var readOnly = (File.GetAttributes(Source) & FileAttributes.ReadOnly) != 0;
            if (readOnly || !CreateHardLink(InPath, Source, IntPtr.Zero))
            {
                File.Copy(Source, InPath);
                File.SetAttributes(InPath, FileAttributes.Normal);
            }

            OnProgress(-1);
            route.Run(this);
            Cancel.ThrowIfCancellationRequested();

            var name = Path.GetFileNameWithoutExtension(Source);
            if (name.EndsWith(".tar", StringComparison.OrdinalIgnoreCase)) name = name.Substring(0, name.Length - 4);
            var outDir = Path.Combine(Dir, "outdir");
            if (Directory.Exists(outDir))
            {
                if (!Directory.EnumerateFileSystemEntries(outDir).Any()) throw new FriendlyException("Nothing came out of the conversion.");
                // notes.txt.gz holds just notes.txt: no need for a folder around it.
                var inner = Path.GetFileNameWithoutExtension(Source);
                var only = Directory.GetFileSystemEntries(outDir);
                if (only.Length == 1 && File.Exists(only[0]) && Path.GetFileName(only[0]) == inner)
                    return MoveUnique(n => File.Move(only[0], n), folder, Path.GetFileNameWithoutExtension(inner), Path.GetExtension(inner));
                return MoveUnique(n => Directory.Move(outDir, n), folder, name, "");
            }
            if (!File.Exists(OutPath) || new FileInfo(OutPath).Length == 0)
                throw new FriendlyException("The conversion didn't produce a file.");
            if (compress)
            {
                if (new FileInfo(OutPath).Length > new FileInfo(Source).Length * 0.95) throw Compressor.AlreadySmall();
                Archives.KeepDownloadMark(this, new[] { OutPath });
                var ext = Path.GetExtension(Out);
                return MoveUnique(n => File.Move(OutPath, n), folder, name + " (compressed)", ext == "." + From ? Path.GetExtension(Source) : ext);
            }
            return MoveUnique(n => File.Move(OutPath, n), folder, name, "." + To);
        }
        catch (UnauthorizedAccessException e) { throw new FriendlyException("Windows wouldn't allow access to a file or folder.", e.Message); }
        finally { DeleteDir(Dir); }
    }

    // Never overwrites: the move itself fails if the name is taken, so there is no check-then-write gap.
    static string MoveUnique(Action<string> move, string folder, string name, string ext)
    {
        for (int i = 0; ; i++)
        {
            var target = Path.Combine(folder, name + (i == 0 ? "" : " (" + i + ")") + ext);
            if (File.Exists(target) || Directory.Exists(target)) continue;
            try { move(target); }
            catch (IOException) { if (!File.Exists(target) && !Directory.Exists(target)) throw; continue; }
            InheritPermissions(target, folder);
            return target;
        }
    }

    // A moved file keeps the permissions of the private folder it was made in, which would lock out others in a shared folder.
    static void InheritPermissions(string path, string folder)
    {
        try
        {
            // With nothing to inherit, resetting would leave a file that nobody can open.
            var applies = File.Exists(path) ? InheritanceFlags.ObjectInherit : InheritanceFlags.ContainerInherit;
            if (!Directory.GetAccessControl(folder, AccessControlSections.Access).GetAccessRules(true, true, typeof(SecurityIdentifier))
                .Cast<FileSystemAccessRule>().Any(r => (r.InheritanceFlags & applies) != 0)) return;
            if (File.Exists(path))
            {
                var rules = File.GetAccessControl(path, AccessControlSections.Access);
                rules.SetAccessRuleProtection(false, false);
                File.SetAccessControl(path, rules);
            }
            else   // Windows passes it on to everything inside
            {
                var rules = Directory.GetAccessControl(path, AccessControlSections.Access);
                rules.SetAccessRuleProtection(false, false);
                Directory.SetAccessControl(path, rules);
            }
        }
        catch (Exception) { }   // no permissions on FAT and exFAT drives. The converted file itself is fine
    }

    // The drive letter alone isn't enough: a folder can be a junction to another drive.
    static bool SameVolume(string a, string b)
    {
        if (!string.Equals(Path.GetPathRoot(a), Path.GetPathRoot(b), StringComparison.OrdinalIgnoreCase)) return false;
        uint x = VolumeSerial(a), y = VolumeSerial(b);
        return x == y || x == 0 || y == 0;   // 0: Windows won't say
    }

    static uint VolumeSerial(string dir)
    {
        var info = new uint[13];   // BY_HANDLE_FILE_INFORMATION. Number 7 is the serial number of the volume
        using (var h = Archives.CreateFile(dir, 0, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero)) return GetFileInformationByHandle(h, info) ? info[7] : 0;
    }

    public static void DeleteDir(string dir)
    {
        for (int i = 0; i < 10 && Directory.Exists(dir); i++)
        {
            try { Directory.Delete(dir, true); }
            catch (IOException) { Thread.Sleep(200); }
            catch (UnauthorizedAccessException) { Thread.Sleep(200); }
        }
    }

    /// <summary>Runs a hidden program in the job folder. Throws on failure; honours Cancel. Returns stdout.</summary>
    public string Run(string exe, string[] args, Action<string> onErrorLine = null, int timeoutSeconds = 0, bool allowFailure = false)
    {
        Cancel.ThrowIfCancellationRequested();
        var psi = new ProcessStartInfo(exe, string.Join(" ", args.Select(Quote)))
        {
            WorkingDirectory = Dir, UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = true,
            StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8,
        };
        var stdout = new StringBuilder();
        var tail = new Queue<string>();
        using (var p = new Process { StartInfo = psi })
        {
            p.OutputDataReceived += (s, e) => { if (e.Data != null) stdout.AppendLine(e.Data); };
            p.ErrorDataReceived += (s, e) =>
            {
                if (e.Data == null) return;
                lock (tail) { tail.Enqueue(e.Data); if (tail.Count > 25) tail.Dequeue(); }
                if (onErrorLine != null) onErrorLine(e.Data);
            };
            p.Start();
            p.StandardInput.Close();
            p.BeginOutputReadLine();
            p.BeginErrorReadLine();
            using (Cancel.Register(() => Kill(p)))
            {
                if (timeoutSeconds > 0 && !p.WaitForExit(timeoutSeconds * 1000))
                {
                    Kill(p);
                    throw new FriendlyException("The conversion took too long and was stopped.");
                }
                p.WaitForExit();
            }
            Cancel.ThrowIfCancellationRequested();
            if (p.ExitCode != 0 && !allowFailure)
            {
                string details;
                lock (tail) details = string.Join("\r\n", tail);
                throw new FriendlyException("The file couldn't be " + (To == Compressor.Target ? "compressed" : "converted") + ". It may be damaged or in an unusual format.", details);
            }
            return stdout.ToString();
        }
    }

    // Takes the programs it started along: soffice.exe, for one, leaves all the work to soffice.bin.
    static void Kill(Process p)
    {
        try
        {
            if (p.HasExited) return;
            var kill = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "taskkill.exe"), "/T /F /PID " + p.Id)
                { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
            using (var k = Process.Start(kill)) k.WaitForExit(5000);
            if (!p.HasExited) p.Kill();
        }
        catch (InvalidOperationException) { }
        catch (System.ComponentModel.Win32Exception) { }
    }

    // Standard Windows argument quoting (CommandLineToArgvW rules).
    static string Quote(string a)
    {
        if (a.Length > 0 && a.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) return a;
        var sb = new StringBuilder("\"");
        int slashes = 0;
        foreach (char c in a)
        {
            if (c == '\\') { slashes++; continue; }
            sb.Append('\\', c == '"' ? slashes * 2 + 1 : slashes).Append(c);
            slashes = 0;
        }
        return sb.Append('\\', slashes * 2).Append('"').ToString();
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateHardLink(string link, string existing, IntPtr security);
    [DllImport("kernel32.dll")]
    static extern bool GetFileInformationByHandle(Microsoft.Win32.SafeHandles.SafeFileHandle file, [Out] uint[] info);
}

/// <summary>A converter program, downloaded once from its official release page and checked against a known hash.</summary>
public class Engine
{
    public string Name, Label, Url, Sha256, Exe, Member;
    public int SizeMB, Strip;

    public static readonly Engine FFmpeg = new Engine {
        Name = "ffmpeg-9.1", Label = "video and audio converter", SizeMB = 114, Exe = "ffmpeg.exe", Member = "*/bin/ffmpeg.exe", Strip = 2,
        Url = "https://github.com/GyanD/codexffmpeg/releases/download/9.1/ffmpeg-9.1-essentials_build.zip",
        Sha256 = "b9bbbb3acece000cbeec994f856649354e52c773807841e78908374b24d658fd" };
    public static readonly Engine Magick = new Engine {
        Name = "imagemagick-7.1.2-38", Label = "image converter", SizeMB = 12, Exe = "magick.exe",
        Url = "https://github.com/ImageMagick/ImageMagick/releases/download/7.1.2-38/ImageMagick-7.1.2-38-portable-Q16-x64.7z",
        Sha256 = "19fa9c5a02bbcb3f980f47b27d2fc3170dc94839dcd412661526676fd92b37a7" };
    public static readonly Engine Pandoc = new Engine {
        Name = "pandoc-3.15", Label = "document converter", SizeMB = 44, Exe = "pandoc.exe", Member = "*/pandoc.exe", Strip = 1,
        Url = "https://github.com/jgm/pandoc/releases/download/3.15/pandoc-3.15-windows-x86_64.zip",
        Sha256 = "e2a4ef90759932b574f4e4afcf624b7f8b9b14cbba8744e86266a9096d351247" };
    public static readonly Engine MuPdf = new Engine {
        Name = "mupdf-1.28.0", Label = "PDF compressor", SizeMB = 94, Exe = "mutool.exe", Member = "*/mutool.exe", Strip = 1,
        Url = "https://mupdf.com/downloads/archive/mupdf-1.28.0-windows.zip",
        Sha256 = "a0ee869bf38ee66b19cd30c281d04e91215f812f0cb20177cd1f69c74c33eb22" };
    public static readonly Engine[] All = { FFmpeg, Magick, Pandoc, MuPdf };

    /// <summary>Windows' own tar.exe (libarchive): zip, 7z, tar, rar and more.</summary>
    public static readonly string Tar = Path.Combine(Environment.SystemDirectory, "tar.exe");

    public static string Root
    {
        get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "FileEasy", "engines"); }
    }

    /// <summary>Full path of the program, downloading it first if needed.</summary>
    public string Ensure(Job job)
    {
        var dir = Path.Combine(Root, Name);
        var exe = Path.Combine(dir, Exe);
        if (File.Exists(exe)) return exe;
        using (var gate = new Mutex(false, "FileEasy-engine-" + Name))
        {
            try { while (!gate.WaitOne(250)) job.Cancel.ThrowIfCancellationRequested(); }
            catch (AbandonedMutexException) { }
            try
            {
                if (File.Exists(exe)) return exe;
                Fetch(job, dir);
                job.OnProgress(-1);
                job.OnStatus(null);
                return exe;
            }
            finally { gate.ReleaseMutex(); }
        }
    }

    void Fetch(Job job, string dir)
    {
        var tmp = dir + ".tmp";
        Job.DeleteDir(tmp);
        Directory.CreateDirectory(tmp);
        var archive = Path.Combine(tmp, "download" + Path.GetExtension(Url));
        try
        {
            job.OnStatus("Getting the " + Label + " (" + SizeMB + " MB, one time only)");
            Download(job, archive);
            var unpacked = Path.Combine(tmp, "x");
            Directory.CreateDirectory(unpacked);
            // Relative names, because tar can't open paths with characters outside the system code page (a user name, say).
            var args = new List<string> { "-xf", Path.GetFileName(archive), "-C", "x", "--strip-components", Strip.ToString() };
            if (Member != null) args.Add(Member);
            try { new Job(archive, "folder") { Dir = tmp, Cancel = job.Cancel }.Run(Tar, args.ToArray()); }
            catch (FriendlyException e)   // the download itself was checked: older versions of Windows can't open 7z files
            {
                throw new FriendlyException("Windows couldn't unpack the " + Label + ". Check that the drive has free space and that you have an up-to-date Windows 11.", e.Details);
            }
            if (!File.Exists(Path.Combine(unpacked, Exe))) throw new FriendlyException("The " + Label + " download was incomplete.");
            if (Directory.Exists(dir)) Job.DeleteDir(dir);
            Directory.Move(unpacked, dir);
        }
        catch (WebException e) { throw new FriendlyException("Couldn't download the " + Label + ". Check your internet connection and try again.", e.Message); }
        finally { Job.DeleteDir(tmp); }
    }

    void Download(Job job, string path)
    {
        ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
        var req = (HttpWebRequest)WebRequest.Create(Url);
        req.UserAgent = "FileEasy";
        req.Timeout = req.ReadWriteTimeout = 30000;
        using (var sha = SHA256.Create())
        using (var res = req.GetResponse())
        using (var body = res.GetResponseStream())
        {
            using (var file = File.Create(path))
            {
                var buf = new byte[1 << 16];
                long done = 0;
                int n;
                while ((n = body.Read(buf, 0, buf.Length)) > 0)
                {
                    job.Cancel.ThrowIfCancellationRequested();
                    sha.TransformBlock(buf, 0, n, null, 0);
                    file.Write(buf, 0, n);
                    done += n;
                    if (res.ContentLength > 0) job.OnProgress((double)done / res.ContentLength);
                }
                sha.TransformFinalBlock(buf, 0, 0);
            }
            var actual = BitConverter.ToString(sha.Hash).Replace("-", "").ToLowerInvariant();
            if (actual != Sha256) throw new FriendlyException("The " + Label + " download failed its safety check, so it was thrown away. Try again.", "SHA-256 " + actual);
        }
    }
}
