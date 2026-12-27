using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

public static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        var cmd = args.Length > 0 ? args[0] : "";
        try
        {
            switch (cmd)
            {
                case "--menu": if (args.Length != 3) return 2; return Queue.Submit(args[1], args[2]);
                case "--convert": if (args.Length != 3) return 2; return ConvertHeadless(args[1], args[2]);
                case "--list":
                    foreach (var f in Formats.Sources()) foreach (var t in Formats.Targets(f)) Print(f + "\t" + t);
                    return 0;
                case "--prefetch":
                    foreach (var e in Engine.All) Print(e.Ensure(new Job("prefetch.x", "x")));
                    return 0;
                case "--install": Setup.Install(); return 0;
                case "--uninstall": Setup.Uninstall(); return 0;
                case "--uninstall-ui":
                    if (MessageBox.Show("Remove FileEasy and its converters? Your files are not touched.", "FileEasy", MessageBoxButtons.OKCancel, MessageBoxIcon.Question) == DialogResult.OK)
                        Setup.Uninstall();
                    return 0;
                case "":
                    Application.EnableVisualStyles();
                    Application.Run(new MainWindow());
                    return 0;
                default:
                    Print("FileEasy --convert <format> <file> | --convert compress <file> | --list | --prefetch | --install | --uninstall");
                    return 2;
            }
        }
        catch (Exception e)
        {
            if (cmd == "" || cmd == "--menu" || cmd == "--uninstall-ui") MessageBox.Show(e.Message, "FileEasy", MessageBoxButtons.OK, MessageBoxIcon.Error);
            else Print("ERROR " + Describe(e));
            return 1;
        }
    }

    static int ConvertHeadless(string to, string file)
    {
        Print(new Job(file, to).Execute());
        return 0;
    }

    public static string Describe(Exception e)
    {
        var f = e as FriendlyException;
        return e.Message + (f != null && f.Details != null ? "\r\n" + f.Details : "");
    }

    static void Print(string s)
    {
        using (var o = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false))) o.WriteLine(s);
    }
}

/// <summary>Per-user install: no admin rights, nothing outside HKCU and %LOCALAPPDATA%.</summary>
public static class Setup
{
    const string Assoc = @"Software\Classes\SystemFileAssociations";
    const string UninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\FileEasy";
    const string ClassicKey = @"Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}";
    const string Verb = "FileEasy", CompressVerb = "FileEasyCompress";   // Explorer sorts by these

    static string Local { get { return Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData); } }
    public static string Dir { get { return Path.Combine(Local, "Programs", "FileEasy"); } }
    public static string Exe { get { return Path.Combine(Dir, "FileEasy.exe"); } }

    public static bool Installed
    {
        get { using (var k = Registry.CurrentUser.OpenSubKey(UninstallKey)) return k != null && File.Exists(Exe); }
    }

    public static void Install()
    {
        var self = Assembly.GetExecutingAssembly().Location;
        Directory.CreateDirectory(Dir);
        if (!string.Equals(self, Exe, StringComparison.OrdinalIgnoreCase)) 
            File.WriteAllBytes(Exe, File.ReadAllBytes(self));   // not File.Copy: that keeps the "downloaded" mark, and Windows would warn on every click

        RemoveMenu();
        foreach (var ext in Formats.Sources())
        {
            if (Formats.Find(ext, Compressor.Target) != null)
                using (var k = Registry.CurrentUser.CreateSubKey(Assoc + @"\." + ext + @"\shell\" + CompressVerb))
                {
                    k.SetValue("MUIVerb", "Compress");
                    k.SetValue("Icon", "\"" + Exe + "\"");
                    k.SetValue("MultiSelectModel", "Player");
                    using (var c = k.CreateSubKey("command")) c.SetValue("", "\"" + Exe + "\" --menu " + Compressor.Target + " \"%1\"");
                }
            var targets = Formats.Targets(ext);
            if (targets.Length == 0) continue;
            using (var k = Registry.CurrentUser.CreateSubKey(Assoc + @"\." + ext + @"\shell\" + Verb))
            {
                k.SetValue("MUIVerb", "Convert to");
                k.SetValue("Icon", "\"" + Exe + "\"");
                k.SetValue("SubCommands", "");
                k.SetValue("MultiSelectModel", "Player");   // allow more than 15 files at once
                for (int i = 0; i < targets.Length; i++)
                    using (var item = k.CreateSubKey(@"shell\" + i.ToString("00") + targets[i]))   // Explorer sorts by key name
                    {
                        item.SetValue("MUIVerb", Formats.Label(targets[i]));
                        item.SetValue("MultiSelectModel", "Player");
                        using (var c = item.CreateSubKey("command")) c.SetValue("", "\"" + Exe + "\" --menu " + targets[i] + " \"%1\"");
                    }
            }
        }
        using (var k = Registry.CurrentUser.CreateSubKey(UninstallKey))
        {
            k.SetValue("DisplayName", "FileEasy");
            k.SetValue("DisplayVersion", Assembly.GetExecutingAssembly().GetName().Version.ToString(3));
            k.SetValue("Publisher", "FileEasy");
            k.SetValue("DisplayIcon", Exe);
            k.SetValue("InstallLocation", Dir);
            k.SetValue("UninstallString", "\"" + Exe + "\" --uninstall-ui");
            k.SetValue("QuietUninstallString", "\"" + Exe + "\" --uninstall");
            k.SetValue("NoModify", 1);
            k.SetValue("NoRepair", 1);
        }
        SHChangeNotify(0x08000000, 0, IntPtr.Zero, IntPtr.Zero);
    }

    static void RemoveMenu()
    {
        using (var root = Registry.CurrentUser.OpenSubKey(Assoc, true))
        {
            if (root == null) return;
            foreach (var ext in root.GetSubKeyNames())
            {
                var ours = new[] { Verb, CompressVerb }.Select(v => ext + @"\shell\" + v).Where(p => { using (var k = root.OpenSubKey(p)) return k != null; }).ToList();
                if (ours.Count == 0) continue;
                ours.ForEach(root.DeleteSubKeyTree);
                // Tidy up parents only if we leave them empty.
                foreach (var p in new[] { ext + @"\shell", ext })
                    using (var k = root.OpenSubKey(p))
                        if (k != null && k.SubKeyCount == 0 && k.ValueCount == 0) { k.Close(); root.DeleteSubKey(p); }
            }
        }
    }

    public static void Uninstall()
    {
        RemoveMenu();
        if (ClassicMenu && ClassicSetByUs) ClassicMenu = false;
        Registry.CurrentUser.DeleteSubKeyTree(UninstallKey, false);
        SHChangeNotify(0x08000000, 0, IntPtr.Zero, IntPtr.Zero);
        Job.DeleteDir(Path.Combine(Local, "FileEasy"));
        var self = Assembly.GetExecutingAssembly().Location;
        if (!string.Equals(self, Exe, StringComparison.OrdinalIgnoreCase)) { Job.DeleteDir(Dir); return; }
        // A running exe can't delete itself: let cmd do it once we've exited.
        Process.Start(new ProcessStartInfo("cmd.exe", "/d /c ping -n 3 127.0.0.1 >nul & rd /s /q \"" + Dir + "\"")
            { CreateNoWindow = true, UseShellExecute = false, WorkingDirectory = Path.GetTempPath() });
    }

    static bool ClassicSetByUs { get { using (var k = Registry.CurrentUser.OpenSubKey(ClassicKey)) return k != null && k.GetValue("FileEasy") != null; } }

    /// <summary>Windows 11 hides classic entries behind "Show more options"; this per-user switch shows the full menu at once.</summary>
    public static bool ClassicMenu
    {
        get { using (var k = Registry.CurrentUser.OpenSubKey(ClassicKey + @"\InprocServer32")) return k != null; }
        set
        {
            if (!value) { Registry.CurrentUser.DeleteSubKeyTree(ClassicKey, false); return; }
            using (var k = Registry.CurrentUser.CreateSubKey(ClassicKey)) k.SetValue("FileEasy", 1);
            using (var k = Registry.CurrentUser.CreateSubKey(ClassicKey + @"\InprocServer32")) k.SetValue("", "");
        }
    }

    [DllImport("shell32.dll")]
    static extern void SHChangeNotify(int eventId, uint flags, IntPtr a, IntPtr b);
}
