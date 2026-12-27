using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using Microsoft.Win32;

/// <summary>Word, Excel, PowerPoint, PDF, Markdown, HTML, e-books and plain text.</summary>
public static class Documents
{
    static readonly string Edge = Registry.GetValue(@"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\msedge.exe", "", null) as string
        ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86), @"Microsoft\Edge\Application\msedge.exe");
    static readonly string Soffice = Path.Combine(Environment.GetEnvironmentVariable("ProgramW6432") ?? "", @"LibreOffice\program\soffice.exe");

    static readonly Func<bool> HasWord = () => Type.GetTypeFromProgID("Word.Application") != null;
    static readonly Func<bool> HasExcel = () => Type.GetTypeFromProgID("Excel.Application") != null;
    static readonly Func<bool> HasPowerPoint = () => Type.GetTypeFromProgID("PowerPoint.Application") != null;
    static readonly Func<bool> HasSoffice = () => File.Exists(Soffice);
    static readonly Func<bool> HasEdge = () => File.Exists(Edge);

    static readonly string[] Texts = { "docx", "docm", "doc", "rtf", "odt" }, Sheets = { "xlsx", "xls", "xlsm", "xlsb", "ods" }, Slides = { "pptx", "ppt", "pptm", "ppsx", "odp" };
    static readonly string[] Markup = { "md", "markdown", "html", "htm", "epub", "rst", "tex", "ipynb", "org" };

    // Best engine first: the first available route for a pair wins, and the menu follows this order.
    public static readonly Route[] Routes =
    {
        new Route { From = Texts, To = new[] { "pdf", "docx", "odt", "rtf", "txt" }, Run = Word, Available = HasWord },
        new Route { From = new[] { "doc", "rtf" }, To = new[] { "html", "md", "epub" }, Run = Word, Available = HasWord },
        new Route { From = new[] { "pdf" }, To = new[] { "docx", "txt" }, Run = Word, Available = HasWord },
        new Route { From = Sheets, To = new[] { "pdf", "xlsx", "ods", "csv", "html" }, Run = Excel, Available = HasExcel },
        new Route { From = new[] { "csv", "tsv" }, To = new[] { "xlsx", "pdf", "ods", "html" }, Run = Excel, Available = HasExcel },
        new Route { From = Slides, To = new[] { "pdf", "pptx", "odp", "png", "jpg" }, Run = PowerPoint, Available = HasPowerPoint },

        new Route { From = Texts, To = new[] { "pdf", "docx", "odt", "rtf", "txt" }, Run = LibreOffice, Available = HasSoffice },
        new Route { From = Sheets, To = new[] { "pdf", "xlsx", "ods", "csv", "html" }, Run = LibreOffice, Available = HasSoffice },
        new Route { From = Slides, To = new[] { "pdf", "pptx", "odp" }, Run = LibreOffice, Available = HasSoffice },

        new Route { From = new[] { "txt" }, To = new[] { "pdf" }, Run = PlainText, Available = HasEdge },
        new Route { From = new[] { "txt" }, To = new[] { "docx", "html", "odt", "rtf", "epub" }, Run = PlainText },
        new Route { From = new[] { "html", "htm" }, To = new[] { "pdf" }, Run = HtmlToPdf, Available = HasEdge },
        new Route { From = Markup.Concat(new[] { "docx", "docm", "odt", "rtf" }).ToArray(), To = new[] { "pdf" }, Run = PandocToPdf, Available = HasEdge },
        new Route { From = Markup.Concat(new[] { "docx", "docm", "odt", "rtf" }).ToArray(), To = new[] { "docx", "html", "md", "txt", "epub", "odt", "rtf" }, Run = j => Pandoc(j, j.In, j.From, j.To, j.Out) },
    };

    // ---------------------------------------------------------------- Office

    static void Word(Job job)
    {
        var viaDocx = job.To == "html" || job.To == "md" || job.To == "epub";
        var output = viaDocx ? "word.docx" : job.Out;
        Office(job, "Word", (app, dir) =>
        {
            dynamic doc = app.Documents.Open(FileName: Path.Combine(dir, job.In), ConfirmConversions: false, ReadOnly: true, AddToRecentFiles: false,
                PasswordDocument: "?", PasswordTemplate: "?", Revert: false, WritePasswordDocument: "?", WritePasswordTemplate: "?",
                Visible: false, OpenAndRepair: false, NoEncodingDialog: true);
            try
            {
                if (job.From == "pdf" && job.To == "txt" && string.IsNullOrWhiteSpace((string)doc.Content.Text))
                    throw new FriendlyException("There is no text in this PDF. It is probably a scan.");
                int format = job.To == "pdf" ? 17 : job.To == "odt" ? 23 : job.To == "rtf" ? 6 : job.To == "txt" ? 7 : 16;
                doc.SaveAs2(FileName: Path.Combine(dir, output), FileFormat: format, AddToRecentFiles: false, Encoding: 65001);
            }
            finally { doc.Close(SaveChanges: 0); }
        });
        if (viaDocx) Pandoc(job, output, "docx", job.To, job.Out);
    }

    static void Excel(Job job)
    {
        Office(job, "Excel", (app, dir) =>
        {
            var plain = job.From == "csv" || job.From == "tsv";
            dynamic book = plain ? FromCsv(job, app) : app.Workbooks.Open(Filename: Path.Combine(dir, job.In), UpdateLinks: 0, ReadOnly: true, Password: "?",
                WriteResPassword: "?", IgnoreReadOnlyRecommended: true, Notify: false, AddToMru: false);
            try
            {
                book.CheckCompatibility = false;
                if (job.To == "xlsx" || job.To == "ods") book.SaveAs(Filename: Path.Combine(dir, job.Out), FileFormat: job.To == "xlsx" ? 51 : 60, AddToMru: false);
                else if (job.To == "pdf") ExcelPdf(job, app, book, Path.Combine(dir, job.Out));
                else WriteSheets(job, app, book, Path.Combine(dir, "shown.txt"));
            }
            finally { book.Close(SaveChanges: false); }
        });
    }

    static void ExcelPdf(Job job, dynamic app, dynamic book, string output)
    {
        var any = false;
        foreach (dynamic sheet in book.Sheets) any |= sheet.Visible == -1 && (sheet.Type != -4167 || app.WorksheetFunction.CountA(sheet.Cells) > 0 || sheet.Shapes.Count > 0);
        if (!any) throw new FriendlyException("There is nothing in this workbook to print.");
        foreach (dynamic sheet in book.Worksheets)
        {
            job.Cancel.ThrowIfCancellationRequested();
            try
            {
                dynamic page = sheet.PageSetup;
                if (page.Zoom is bool) continue;     // the author already chose "fit to pages"
                string area = page.PrintArea;
                if ((string.IsNullOrEmpty(area) ? sheet.UsedRange : sheet.Range[area]).Width > 500) page.Orientation = 2;
                page.Zoom = false;
                page.FitToPagesWide = 1;
                page.FitToPagesTall = false;
            }
            catch (COMException) { }                 // protected sheet, or no printer installed: print it as it is
        }
        book.ExportAsFixedFormat(Type: 0, Filename: output, OpenAfterPublish: false);
    }

    static void WriteSheets(Job job, dynamic app, dynamic book, string scratch)
    {
        var tables = new List<KeyValuePair<string, List<string[]>>>();
        foreach (dynamic sheet in book.Worksheets)
        {
            job.Cancel.ThrowIfCancellationRequested();
            if (sheet.Visible == -1 && app.WorksheetFunction.CountA(sheet.Cells) > 0)
                tables.Add(new KeyValuePair<string, List<string[]>>((string)sheet.Name, ReadCells(job, book, sheet, job.To == "html", scratch)));
        }
        if (tables.Count == 0) throw new FriendlyException("There is no data in this workbook.");

        if (job.To == "html")
        {
            var html = new StringBuilder("<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"><title>" + WebUtility.HtmlEncode(Title(job)) + "</title>\n" + Css + "</head><body>\n");
            foreach (var t in tables)
            {
                if (tables.Count > 1) html.Append("<h2>" + WebUtility.HtmlEncode(t.Key) + "</h2>\n");
                html.Append("<table>\n");
                foreach (var row in t.Value)
                    html.Append("<tr>" + string.Concat(row.Select(c => "<td>" + WebUtility.HtmlEncode(c).Replace("\n", "<br>") + "</td>")) + "</tr>\n");
                html.Append("</table>\n");
            }
            File.WriteAllText(job.OutPath, html + "</body></html>\n");
            return;
        }
        var used = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var t in tables)
        {
            var name = string.Concat(t.Key.Select(c => Path.GetInvalidFileNameChars().Contains(c) ? '_' : c)).TrimEnd('.', ' ');
            if (Archives.Device.IsMatch(name)) name = "_" + name;
            var free = name;
            for (int i = 2; !used.Add(free); i++) free = name + " (" + i + ")";   // "<30" and ">30" both become "_30"
            var path = tables.Count == 1 ? job.OutPath : Path.Combine(job.OutDir, free + ".csv");
            // With a byte order mark, or Excel shows accents as garbage when the file is opened again.
            File.WriteAllLines(path, t.Value.Select(r => string.Join(",", r.Select(CsvField))), new UTF8Encoding(true));
        }
    }

    static string CsvField(string s) { return s.IndexOfAny(new[] { ',', '"', '\n', '\r' }) < 0 ? s : "\"" + s.Replace("\"", "\"\"") + "\""; }

    // Excel's own CSV export writes what the cell shows (1.23E+12). Take the real values, and that only where it's better.
    static List<string[]> ReadCells(Job job, dynamic book, dynamic sheet, bool asShown, string scratch)
    {
        try { sheet.UsedRange.Columns.AutoFit(); } catch (COMException) { }   // narrow columns show "####". Protected sheets refuse
        dynamic used = sheet.UsedRange;
        int top = used.Row, left = used.Column, rows = top + used.Rows.Count - 1, cols = left + used.Columns.Count - 1;
        dynamic range = sheet.Range[sheet.Cells[1, 1], sheet.Cells[rows, Math.Max(cols, 2)]];   // two columns or more: a single cell is not returned as an array
        object[,] typed = range.Value, raw = range.Value2;
        sheet.Activate();
        book.SaveAs(Filename: scratch, FileFormat: 42, AddToMru: false);     // Unicode text, tab separated: every version of Excel has it
        var shown = DataFiles.Cells(job, ReadText(scratch), '\t', true);
        var result = new List<string[]>();
        for (int r = 1; r <= rows; r++)
        {
            var row = new string[cols];
            for (int c = 1; c <= cols; c++)
            {
                object v = raw[r, c];
                if (typed[r, c] is DateTime) v = typed[r, c];
                var date = v as DateTime?;
                int y = r - top, x = c - left;                      // the export starts at the first used cell, not at A1
                var text = y >= 0 && x >= 0 && y < shown.Count && x < shown[y].Count ? shown[y][x] : "";
                if (v is int || (date != null && (asShown || date.Value.Year < 1901)) || (v is double && (asShown || text.Contains(":")) && !Regex.IsMatch(text, @"^#|E[+-][0-9]")))
                    row[c - 1] = text;                                                           // errors, times and durations
                else if (date != null) row[c - 1] = date.Value.ToString(date.Value.TimeOfDay == TimeSpan.Zero ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
                else if (v is double) row[c - 1] = Number((double)v);
                else if (v is bool) row[c - 1] = (bool)v ? "TRUE" : "FALSE";
                else row[c - 1] = v == null ? "" : v.ToString();
            }
            result.Add(row);
        }
        while (result.Count > 0 && result[result.Count - 1].All(c => c == "")) result.RemoveAt(result.Count - 1);
        return result;
    }

    static string Number(double d)
    {
        var s = d.ToString("G15", CultureInfo.InvariantCulture);
        return s.Contains("E") && Math.Abs(d) < 1e20 && Math.Abs(d) > 1e-9 ? ((decimal)d).ToString(CultureInfo.InvariantCulture) : s;
    }

    // Excel guesses types when it opens a CSV itself and ruins 007, long IDs and dates, so the cells are filled in here.
    static dynamic FromCsv(Job job, dynamic app)
    {
        var rows = DataFiles.ReadTable(job, ReadText(job.InPath));
        foreach (var r in rows) for (int c = 0; c < r.Count; c++) r[c] = r[c].Replace("\r\n", "\n");   // how Excel breaks lines in a cell
        int cols = rows.Count == 0 ? 0 : rows.Max(r => r.Count);
        if (cols == 0) throw new FriendlyException("This file is empty.");
        if (rows.Count > 1048576 || cols > 16384) throw new FriendlyException("This file has more rows or columns than Excel can hold.");
        if (rows.Any(r => r.Any(c => c.Length > 32767))) throw new FriendlyException("A cell in this file has more text than Excel can hold.");

        dynamic book = app.Workbooks.Add(-4167);   // a single worksheet
        dynamic sheet = book.Worksheets[1];
        var formats = new string[cols];
        for (int c = 0; c < cols; c++)
        {
            formats[c] = NumberFormat(rows.Skip(1).Where(r => c < r.Count && r[c] != "").Select(r => r[c]));
            sheet.Range[sheet.Cells[1, c + 1], sheet.Cells[rows.Count, c + 1]].NumberFormat = formats[c] ?? "@";
            if (NumberFormat(rows[0].Skip(c).Take(1)) != formats[c]) sheet.Cells[1, c + 1].NumberFormat = "@";
        }
        const int block = 5000;
        for (int start = 0; start < rows.Count; start += block)
        {
            job.Cancel.ThrowIfCancellationRequested();
            int n = Math.Min(block, rows.Count - start);
            var cells = new object[n, cols];
            for (int r = 0; r < n; r++)
                for (int c = 0; c < rows[start + r].Count; c++)
                {
                    var s = rows[start + r][c];
                    if (s == "") continue;
                    var number = formats[c] != null && (start + r > 0 || NumberFormat(new[] { s }) == formats[c]);
                    // Excel swallows a leading apostrophe unless it is doubled.
                    cells[r, c] = number ? (object)double.Parse(s, CultureInfo.InvariantCulture) : s[0] == '\'' ? "'" + s : s;
                }
            sheet.Range[sheet.Cells[start + 1, 1], sheet.Cells[start + n, cols]].Value2 = cells;
        }
        sheet.Columns.AutoFit();
        foreach (var c in Enumerable.Range(1, cols))
            if (sheet.Columns[c].ColumnWidth > 60) { sheet.Columns[c].ColumnWidth = 60; sheet.Columns[c].WrapText = true; }
        return book;
    }

    /// <summary>The Excel format that shows every value exactly as written, or null if the column has to stay text.</summary>
    static string NumberFormat(IEnumerable<string> values)
    {
        int count = 0, min = int.MaxValue, max = 0;
        var trailingZero = false;
        foreach (var s in values)
        {
            if (!Regex.IsMatch(s, @"^(?!-0(\.0*)?$)-?(0|[1-9][0-9]*)(\.[0-9]+)?$") || s.Count(char.IsDigit) > 15) return null;
            var decimals = s.Contains(".") ? s.Length - s.IndexOf('.') - 1 : 0;
            trailingZero |= decimals > 0 && s.EndsWith("0");
            min = Math.Min(min, decimals); max = Math.Max(max, decimals); count++;
        }
        if (count == 0 || (min != max && trailingZero)) return null;   // 1.9 and 1.10 are versions, not numbers
        return min != max ? "General" : max == 0 ? "0" : "0." + new string('0', max);
    }

    static void PowerPoint(Job job)
    {
        Office(job, "PowerPoint", (app, dir) =>
        {
            // PowerPoint takes passwords in the file name: "path::password::". A wrong one fails instead of asking.
            dynamic deck = app.Presentations.Open(FileName: Path.Combine(dir, job.In) + "::?::", ReadOnly: -1, Untitled: 0, WithWindow: 0);
            try
            {
                int count = deck.Slides.Count;
                if (count == 0) throw new FriendlyException("There are no slides in this presentation.");
                if (job.To != "png" && job.To != "jpg") { deck.SaveCopyAs(Path.Combine(dir, job.Out), job.To == "pdf" ? 32 : job.To == "odp" ? 35 : 24); return; }
                int height = (int)Math.Round(1920.0 * deck.PageSetup.SlideHeight / deck.PageSetup.SlideWidth);
                for (int i = 1; i <= count; i++)
                {
                    job.Cancel.ThrowIfCancellationRequested();
                    var path = count == 1 ? job.OutPath : Path.Combine(job.OutDir, "Slide " + i.ToString(new string('0', count.ToString().Length)) + "." + job.To);
                    deck.Slides[i].Export(path, job.To.ToUpperInvariant(), 1920, height);
                    job.OnProgress((double)i / count);
                }
            }
            finally { deck.Close(); }
        });
    }

    /// <summary>Runs work in a hidden Office program of our own. The user's open documents are never touched.</summary>
    static void Office(Job job, string name, Action<dynamic, string> work)
    {
        CheckFile(job);
        // Excel won't save under a folder with [ or ] in its name, and the job folder may be inside one.
        var dir = job.Dir;
        if (dir.IndexOfAny(new[] { '[', ']' }) >= 0)
        {
            dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Temp", Path.GetFileName(job.Dir) + "-office");
            Directory.CreateDirectory(dir);
            File.Copy(job.InPath, Path.Combine(dir, job.In));
        }
        var process = name == "Word" ? "WINWORD" : name == "Excel" ? "EXCEL" : "POWERPNT";
        int ours = 0;                       // process id, once we know it is one we started
        string stopped = null;
        dynamic app = null;
        IMessageFilter oldFilter;
        CoRegisterMessageFilter(new RetryWhenBusy(), out oldFilter);
        // PowerPoint only ever runs once, so conversions take turns. The user may be in it too: then it isn't ours.
        using (var gate = new Mutex(false, "FileEasy-" + name))
        {
            var held = false;
            var helpers = new int[0];
            try
            {
                while (name == "PowerPoint" && !held)
                {
                    job.Cancel.ThrowIfCancellationRequested();
                    try { held = gate.WaitOne(250); } catch (AbandonedMutexException) { held = true; }
                }
                var notices = PdfNotices();
                helpers = Process.GetProcessesByName("PDFREFLOW").Select(p => p.Id).ToArray();
                var session = Process.GetCurrentProcess().SessionId;
                var before = Process.GetProcessesByName(process).Where(p => p.SessionId == session).Select(p => p.Id).ToArray();
                Action<string> stop = why =>
                {
                    if (stopped == null) stopped = why;
                    if (ours != 0 && !Windows(ours).Any(w => w.Value != "#32770")) try { Process.GetProcessById(ours).Kill(); } catch (Exception) { }
                };
                using (job.Cancel.Register(() => stop("cancelled")))
                using (new Timer(delegate { stop("timeout"); }, null, TimeSpan.FromMinutes(10), TimeSpan.FromSeconds(5)))
                using (new Timer(delegate { if (job.From == "pdf") foreach (var w in PdfNotices().Except(notices)) PostMessage(w, 0x111, new IntPtr(1), IntPtr.Zero);   /* WM_COMMAND, IDOK */ }, null, 300, 300))
                {
                    app = Activator.CreateInstance(Type.GetTypeFromProgID(name + ".Application"));
                    int security = 1, alerts = 0;
                    var shared = name == "PowerPoint" ? before.Length > 0 : (bool)app.UserControl;   // never quit one that was there already
                    try
                    {
                        dynamic blank = name == "Word" ? app.Documents.Add(Visible: false) : null;     // Word has no window to identify it by until a document is open
                        var pid = name == "PowerPoint" ? Process.GetProcessesByName(process).First(p => p.SessionId == session).Id
                            : ProcessOf(new IntPtr((int)(blank != null ? blank.ActiveWindow.Hwnd : app.Hwnd)));
                        if (blank != null) blank.Close(SaveChanges: 0);
                        shared |= before.Contains(pid);
                        if (!shared) ours = pid;
                        if (stopped != null) stop(stopped);
                        security = (int)app.AutomationSecurity; alerts = Convert.ToInt32((object)app.DisplayAlerts);
                        app.AutomationSecurity = 3;                                                     // no macros
                        if (name == "PowerPoint") app.DisplayAlerts = 1; else app.DisplayAlerts = 0;    // no questions
                        work(app, dir);
                    }
                    finally
                    {
                        try
                        {
                            if (!shared && ours == 0 && name == "Word") app.Quit(SaveChanges: 0);   // didn't get past the blank document
                            else if (!shared && (name == "Word" ? app.Documents : name == "Excel" ? app.Workbooks : app.Presentations).Count == 0) app.Quit();
                            else
                            {
                                app.AutomationSecurity = security; app.DisplayAlerts = alerts;
                                if (!shared) { app.Visible = -1; ours = 0; }     // the user opened something in it meanwhile: it's theirs now
                            }
                        }
                        catch (COMException) { }                                 // already stopped
                    }
                }
            }
            catch (COMException e)
            {
                job.Cancel.ThrowIfCancellationRequested();
                if (stopped != null) throw new FriendlyException("The conversion took too long and was stopped.");
                if (e.ErrorCode == unchecked((int)0x80010001) || e.ErrorCode == unchecked((int)0x8001010A)) throw new FriendlyException(name + " is busy. Close any message it is showing and try again.");
                if (e.ErrorCode == unchecked((int)0x800A1520) || e.Message.IndexOf("password", StringComparison.OrdinalIgnoreCase) >= 0) throw new FriendlyException(Locked);
                throw new FriendlyException(name + " couldn't convert this file. It may be damaged or password-protected.", e.Message);
            }
            finally
            {
                if (stopped != null && job.From == "pdf")                      // Word's helper outlives it when stopped
                    foreach (var p in Process.GetProcessesByName("PDFREFLOW").Where(p => !helpers.Contains(p.Id))) try { p.Kill(); } catch (Exception) { }
                app = null;
                GC.Collect(); GC.WaitForPendingFinalizers(); GC.Collect();   // lets go of every Office object, or it keeps running
                IMessageFilter ignored;
                CoRegisterMessageFilter(oldFilter, out ignored);
                if (ours != 0 && held) WaitOrKill(ours);                       // the next presentation must not land in one that is closing
                else if (ours != 0) new Thread(() => WaitOrKill(ours)).Start();   // Word takes seconds to go away. The user needn't wait for that
                if (held) gate.ReleaseMutex();
                if (dir != job.Dir)
                {
                    try
                    {
                        File.Delete(Path.Combine(dir, job.In));
                        foreach (var f in Directory.GetFiles(dir).Where(f => !Path.GetFileName(f).StartsWith("~"))) File.Move(f, Path.Combine(job.Dir, Path.GetFileName(f)));
                    }
                    finally { Job.DeleteDir(dir); }
                }
            }
        }
    }

    const string Locked = "This file is password-protected. Remove the password first, then try again.";

    static void WaitOrKill(int pid)
    {
        try { using (var p = Process.GetProcessById(pid)) if (!p.WaitForExit(8000) && !Windows(pid).Any()) p.Kill(); }
        catch (ArgumentException) { }                     // already gone
        catch (InvalidOperationException) { }
        catch (System.ComponentModel.Win32Exception) { }
    }

    // Word shows "Word will now convert your PDF..." from a helper process whatever DisplayAlerts says.
    static List<IntPtr> PdfNotices()
    {
        return Process.GetProcessesByName("PDFREFLOW").SelectMany(p => Windows(p.Id)).Where(w => w.Value == "#32770").Select(w => w.Key).ToList();
    }

    /// <summary>Stops early on files that Office would misread or ask questions about.</summary>
    internal static void CheckFile(Job job)
    {
        var zip = new[] { "docx", "docm", "odt", "xlsx", "xlsm", "xlsb", "ods", "pptx", "pptm", "ppsx", "odp", "epub" }.Contains(job.From);
        if (!zip && job.From != "pdf") return;
        var latin = Encoding.GetEncoding(28591);
        var start = latin.GetString(ReadBytes(job.InPath, 1024));
        if (zip && start.StartsWith("\xD0\xCF\x11\xE0"))   // encrypted Office files are wrapped in the old container format
        {
            if (latin.GetString(ReadBytes(job.InPath)).Contains(string.Join("\0", "EncryptedPackage".ToCharArray()))) throw new FriendlyException(Locked);
        }
        else if (zip ? !start.StartsWith("PK") : !start.Contains("%PDF-"))
            throw new FriendlyException("This file is damaged, or it isn't really " + job.From.ToUpperInvariant() + ".");
        else if (job.From.StartsWith("od") && job.Run(Engine.Tar, new[] { "-xOf", job.In, "META-INF/manifest.xml" }, null, 60, true).Contains("encryption-data"))
            throw new FriendlyException(Locked);
        else if (job.From == "pdf" && latin.GetString(ReadBytes(job.InPath)).Contains("/Encrypt"))
            throw new FriendlyException(Locked);
    }

    // ---------------------------------------------------------------- LibreOffice, Pandoc, Edge

    // Only used when Microsoft Office isn't installed.
    static void LibreOffice(Job job)
    {
        CheckFile(job);
        var filter = job.To == "txt" ? "txt:Text (encoded):UTF8" : job.To == "csv" ? "csv:Text - txt - csv (StarCalc):44,34,76,1,,0,false,true,false,false,false,-1" : job.To;   // -1: every sheet, as in-<name>.csv
        try { job.Run(Soffice, new[] { "-env:UserInstallation=" + new Uri(Path.Combine(job.Dir, "lo")).AbsoluteUri, "--headless", "--norestore", "--convert-to", filter, "--outdir", ".", job.In }, null, 600); }
        catch (FriendlyException e)
        {
            // It names the files after the sheets, and gives up on characters that Windows doesn't allow.
            if (job.To != "csv" || !Directory.EnumerateFiles(job.Dir, "in-*.csv").Any()) throw;
            throw new FriendlyException("LibreOffice couldn't save every sheet. If the name of a sheet contains < > | or a quote mark, rename it and try again.", e.Details);
        }
        var made = Path.Combine(job.Dir, "in." + job.To);
        if (File.Exists(made)) File.Move(made, job.OutPath);
        if (job.To != "csv" || File.Exists(job.OutPath)) return;
        var sheets = Directory.GetFiles(job.Dir, "in-*.csv").Where(f => ReadText(f).Trim() != "").ToArray();   // like Excel: no files for empty sheets
        if (sheets.Length == 0) throw new FriendlyException("There is no data in this workbook.");
        foreach (var f in sheets) File.Move(f, sheets.Length == 1 ? job.OutPath : Path.Combine(job.OutDir, Path.GetFileName(f).Substring(3)));
    }

    static void Pandoc(Job job, string input, string from, string to, string output)
    {
        CheckFile(job);
        var pandoc = Engine.Pandoc.Ensure(job);
        var container = new[] { "docx", "docm", "odt", "epub", "rtf" }.Contains(from);
        if (!container)
        {
            File.WriteAllText(Path.Combine(job.Dir, "source"), ReadText(Path.Combine(job.Dir, input)));
            input = "source";
        }
        var folder = Path.GetDirectoryName(job.Source);
        var split = folder.Contains(";");      // --resource-path is a list, separated by ";". The filter goes to such a folder itself
        File.WriteAllText(Path.Combine(job.Dir, "safe.lua"), Filter.Replace("SOURCE_FOLDER", split ? folder.Replace('\\', '/') : "."));
        File.WriteAllText(Path.Combine(job.Dir, "head.html"), Css);
        var reader = from == "docm" ? "docx" : from == "md" || from == "markdown" ? "gfm" : from == "htm" ? "html" : from == "tex" ? "latex" : from;
        // The sandbox stops documents from reading other files or the internet. The filter lets in local pictures only.
        var args = new List<string> { "--sandbox", "--standalone", "--wrap=none", "--lua-filter=safe.lua", "--resource-path=" + (split ? "." : folder),
            "-M", "fallback=" + Title(job), "-t", to == "txt" ? "plain" : to == "md" ? "gfm" : to, "-o", output, input };
        if (to.StartsWith("html")) args.AddRange(new[] { "--embed-resources", "--mathml", "-H", "head.html" });
        if (to == "md" && (container || from == "ipynb")) args.Add("--extract-media=images");
        try { job.Run(pandoc, args.Concat(new[] { "-f", reader }).ToArray(), null, 600); }
        catch (FriendlyException)
        {
            if (reader != "gfm") throw;
            job.Run(pandoc, args.Concat(new[] { "-f", "gfm-yaml_metadata_block" }).ToArray(), null, 600);   // a "---" block on top that isn't valid YAML
        }

        var images = Path.Combine(job.Dir, "images");
        if (!Directory.Exists(images)) return;
        Directory.Move(images, Path.Combine(job.OutDir, "images"));
        File.Move(Path.Combine(job.Dir, output), Path.Combine(job.OutDir, Title(job) + ".md"));
    }

    static string Title(Job job) { return Path.GetFileNameWithoutExtension(job.Source); }

    // FORMAT "html5" means the page is only a step towards PDF, "html" is a page for the user.
    const string Filter = @"
local harmless = { sub=1, sup=1, kbd=1, mark=1, u=1, s=1, b=1, i=1, em=1, strong=1, small=1, del=1, ins=1 }
local function parse(e) return pandoc.read(e.text, 'html', nil, {}).blocks end
local function image(i)
  local src = i.src:gsub('%%(%x%x)', function(h) return string.char(tonumber(h, 16)) end)
  if src:match('^data:') or not (src:match('^%s*[/\\]') or src:match('^%s*%a[%w+.-]+:')) then return end
  if FORMAT == 'html' and src:match('^https?:') then
    local function quote(s) return s:gsub('&', '&amp;'):gsub('""', '&quot;'):gsub('<', '&lt;') end
    return pandoc.RawInline('html', '<img data-external=""1"" src=""' .. quote(i.src) .. '"" alt=""' .. quote(pandoc.utils.stringify(i.caption)) .. '"">')
  end
  return pandoc.Link(#i.caption > 0 and i.caption or i.src, i.src)
end
function Pandoc(doc)
  local meta, keep = doc.meta, {}
  for _, k in ipairs { 'title', 'subtitle', 'author', 'date', 'lang' } do keep[k] = meta[k] end
  if FORMAT:match('html') then keep.pagetitle = meta.title or meta.fallback end
  if FORMAT:match('epub') then keep.title = meta.title or meta.fallback end
  doc.meta = pandoc.Meta(keep)
  if FORMAT == 'gfm' or FORMAT == 'plain' then return doc end
  doc = doc:walk {
    RawBlock = function(e) if e.format:match('html') then return parse(e) end end,
    RawInline = function(e)
      if not e.format:match('html') then return end
      if FORMAT:match('html') and harmless[e.text:match('^</?(%a+)>$')] then return end
      return pandoc.utils.blocks_to_inlines(parse(e))
    end }
  return pandoc.system.with_working_directory(""SOURCE_FOLDER"", function() return pandoc.mediabag.fill(doc:walk { Image = image }) end)
end
";

    const string Css = @"<style>
body { font: 11pt/1.55 'Segoe UI', Calibri, sans-serif; color: #1f1f1f; max-width: 46em; margin: 2em auto; padding: 0 1em; overflow-wrap: break-word; }
h1, h2, h3, h4 { line-height: 1.25; margin: 1.4em 0 .5em; break-after: avoid; }
img { max-width: 100%; height: auto; }
table { border-collapse: collapse; margin: 1em 0; }
th, td { border: 1px solid #c8c8c8; padding: .3em .6em; text-align: left; vertical-align: top; }
tr, img { break-inside: avoid; }
pre { background: #f5f5f5; padding: .8em 1em; white-space: pre-wrap; }
code, pre { font-family: Consolas, monospace; font-size: .92em; }
blockquote { border-left: 3px solid #c8c8c8; margin-left: 0; padding-left: 1em; color: #555; }
@media print { body { max-width: none; margin: 0; padding: 0; } }
</style>
";

    static void PlainText(Job job)
    {
        var text = ReadText(job.InPath);
        if (string.IsNullOrWhiteSpace(text)) throw new FriendlyException("This file is empty.");
        text = WebUtility.HtmlEncode(text.Replace("\r\n", "\n").Replace('\r', '\n').Replace('\f', '\n'));
        if (job.To == "html" || job.To == "pdf")
        {
            var page = "<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"><title>" + WebUtility.HtmlEncode(Title(job)) + "</title>\n" + Css
                + "</head><body><pre style=\"background:none;padding:0\">\n" + text + "</pre></body></html>\n";
            if (job.To == "html") File.WriteAllText(job.OutPath, page); else PrintPdf(job, page);
            return;
        }
        var lines = text.Replace("\t", "    ").Split('\n').Select(l => new string('\xA0', l.Length - l.TrimStart(' ').Length) + l.TrimStart(' '));
        var blocks = Regex.Split(string.Join("\n", lines), @"\n\s*\n").Select(b => "<div class=\"line-block\">" + b.Trim('\n').Replace("\n", "<br />") + "</div>\n");
        File.WriteAllText(Path.Combine(job.Dir, "text.html"), string.Concat(blocks));
        Pandoc(job, "text.html", "html", job.To, job.Out);
    }

    static void PandocToPdf(Job job)
    {
        Pandoc(job, job.In, job.From, "html5", "page.html");
        PrintPdf(job, File.ReadAllText(Path.Combine(job.Dir, "page.html")));
    }

    static void HtmlToPdf(Job job)
    {
        var html = Inline(ReadText(job.InPath), Path.GetDirectoryName(job.Source));
        if (html.IndexOf("<style", StringComparison.OrdinalIgnoreCase) < 0) html = Css + html;
        PrintPdf(job, html);
    }

    // Local pictures and style sheets are put into the page, so that Edge can be denied every file and address.
    static string Inline(string html, string folder)
    {
        html = Replace(html, @"(<style\b[^>]*>)([\s\S]*?)(?=</style)", m => m.Groups[1].Value + Imports(m.Groups[2].Value, folder, new HashSet<string>()));
        html = Replace(html, @"<link\b[^>]*?\bhref\s*=\s*(?:""([^""]*)""|'([^']*)'|([^\s>]+))[^>]*>", m =>
        {
            var path = m.Value.IndexOf("stylesheet", StringComparison.OrdinalIgnoreCase) < 0 ? null : LocalFile(m, folder);
            return path == null ? "" : "<style>" + StyleSheet(path, new HashSet<string>()) + "</style>";
        });
        html = Replace(html, @"\bsrcset\s*=\s*(""[^""]*""|'[^']*')", m => "");
        html = Replace(html, @"(?<=<img\b[^>]*?\s)src\s*=\s*(?:""([^""]*)""|'([^']*)'|([^\s>]+))", m =>
        {
            var path = LocalFile(m, folder);
            return path == null ? m.Value : "src=\"" + DataUri(path) + "\"";
        });
        return InlineUrls(html, folder);
    }

    static string StyleSheet(string path, HashSet<string> seen)
    {
        var folder = Path.GetDirectoryName(path);
        return InlineUrls(Imports(ReadText(path), folder, seen), folder).Replace("</", "<\\/");
    }

    // Puts the style sheets that this one loads in place of the @import rules. seen stops circles.
    static string Imports(string css, string folder, HashSet<string> seen)
    {
        if (css.IndexOf("@import", StringComparison.OrdinalIgnoreCase) < 0) return css;
        css = Replace(css, @"/\*[\s\S]*?\*/", m => " ");
        return Replace(css, @"@import\s*(?:url\(\s*)?(?:""([^""]*)""|'([^']*)'|([^\s;""')]+))\s*\)?([^;{}]*)(?:;|\z)", m =>
        {
            var path = LocalFile(m, folder);
            var media = m.Groups[4].Value.Trim();
            if (path == null || !seen.Add(Path.GetFullPath(path).ToLowerInvariant() + "|" + media)) return "";
            var sheet = StyleSheet(path, seen);
            return media == "" || Regex.IsMatch(media, @"^(layer|supports)\b", RegexOptions.IgnoreCase) ? sheet : "@media " + media + " {\n" + sheet + "\n}";
        });
    }

    static string InlineUrls(string css, string folder)
    {
        return Replace(css, @"\burl\(\s*(?:""([^""]*)""|'([^']*)'|([^)'""]*?))\s*\)", m =>
        {
            var path = LocalFile(m, folder);
            return path == null ? m.Value : "url(" + DataUri(path) + ")";
        });
    }

    static string Replace(string s, string pattern, MatchEvaluator with)
    {
        return Regex.Replace(s, pattern, with, RegexOptions.IgnoreCase, TimeSpan.FromSeconds(30));
    }

    static string LocalFile(Match m, string folder)
    {
        var url = m.Groups[1].Value + m.Groups[2].Value + m.Groups[3].Value;
        if (url.Length > 1000) return null;   // already embedded
        url = Uri.UnescapeDataString(WebUtility.HtmlDecode(url).Split('?', '#')[0]).Trim();
        if (url == "" || url.IndexOfAny(Path.GetInvalidPathChars()) >= 0 || url.Contains(":") || url[0] == '/' || url[0] == '\\') return null;   // not a relative path: could be the internet or a network share
        var path = Path.Combine(folder, url.Replace('/', '\\'));
        return File.Exists(path) ? path : null;
    }

    static string DataUri(string path)
    {
        var ext = Path.GetExtension(path).TrimStart('.').ToLowerInvariant();
        return "data:image/" + (ext == "svg" ? "svg+xml" : ext == "jpg" ? "jpeg" : ext) + ";base64," + Convert.ToBase64String(File.ReadAllBytes(path));
    }

    static void PrintPdf(Job job, string html)
    {
        html = Replace(html, @"<meta\b[^>]*>", m => " ");   // our own charset and rules, and no redirects
        var type = Regex.Match(html, @"\A\s*<!doctype[^>]*>", RegexOptions.IgnoreCase).Value;
        html = (type == "" ? "<!DOCTYPE html>" : type) + "<meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src data:; font-src data:; style-src 'unsafe-inline'\">"
            + "<style>@page { size: " + (RegionInfo.CurrentRegion.IsMetric ? "A4" : "letter") + "; margin: 16mm }</style>" + html.Substring(type.Length);
        var page = Path.Combine(job.Dir, "print.html");
        File.WriteAllText(page, html);
        job.Run(Edge, new[] { "--headless", "--disable-gpu", "--no-first-run", "--no-default-browser-check", "--disable-extensions", "--disable-sync", "--disable-background-networking",
            "--proxy-server=127.0.0.1:9", "--host-resolver-rules=MAP * ~NOTFOUND", "--user-data-dir=" + Path.Combine(job.Dir, "edge"),
            "--no-pdf-header-footer", "--print-to-pdf=" + job.OutPath, new Uri(page).AbsoluteUri }, null, 300);
    }

    /// <summary>Also works while the file is open in Word or Excel, unlike File.ReadAllBytes.</summary>
    static byte[] ReadBytes(string path, int max = int.MaxValue)
    {
        using (var f = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
        using (var r = new BinaryReader(f)) return r.ReadBytes((int)Math.Min(f.Length, max));
    }

    /// <summary>Reads text whatever its encoding: byte order mark, then UTF-8, then what the page says, then the Windows code page.</summary>
    static string ReadText(string path)
    {
        var bytes = ReadBytes(path);
        using (var r = new StreamReader(new MemoryStream(bytes), new UTF8Encoding(false, true), true))
            try { return r.ReadToEnd().Replace("\0", ""); } catch (DecoderFallbackException) { }
        var encoding = Encoding.Default;
        var named = Regex.Match(Encoding.ASCII.GetString(bytes, 0, Math.Min(bytes.Length, 2048)), @"<meta[^>]+charset\s*=\s*[""']?([\w-]+)", RegexOptions.IgnoreCase);
        if (named.Success && !named.Groups[1].Value.StartsWith("utf", StringComparison.OrdinalIgnoreCase)) try { encoding = Encoding.GetEncoding(named.Groups[1].Value); } catch (ArgumentException) { }
        return encoding.GetString(bytes).Replace("\0", "");
    }

    // ---------------------------------------------------------------- Windows plumbing

    /// <summary>Visible top-level windows of a process, with their class names.</summary>
    static List<KeyValuePair<IntPtr, string>> Windows(int pid)
    {
        var found = new List<KeyValuePair<IntPtr, string>>();
        EnumWindows((h, l) =>
        {
            var name = new StringBuilder(256);
            if (IsWindowVisible(h) && ProcessOf(h) == pid && GetClassName(h, name, 256) > 0) found.Add(new KeyValuePair<IntPtr, string>(h, name.ToString()));
            return true;
        }, IntPtr.Zero);
        return found;
    }

    static int ProcessOf(IntPtr window) { int pid; GetWindowThreadProcessId(window, out pid); return pid; }

    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc e, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern int GetWindowThreadProcessId(IntPtr h, out int pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int max);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, int msg, IntPtr w, IntPtr l);
    [DllImport("ole32.dll")] static extern int CoRegisterMessageFilter(IMessageFilter f, out IMessageFilter old);

    [ComImport, Guid("00000016-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMessageFilter
    {
        [PreserveSig] int HandleInComingCall(int type, IntPtr caller, int ticks, IntPtr info);
        [PreserveSig] int RetryRejectedCall(IntPtr callee, int ticks, int reject);
        [PreserveSig] int MessagePending(IntPtr callee, int ticks, int type);
    }

    /// <summary>Office refuses calls while it is busy. Ask again for up to 30 seconds instead of failing.</summary>
    class RetryWhenBusy : IMessageFilter
    {
        public int HandleInComingCall(int type, IntPtr caller, int ticks, IntPtr info) { return 0; }
        public int RetryRejectedCall(IntPtr callee, int ticks, int reject) { return ticks < 30000 ? 250 : -1; }
        public int MessagePending(IntPtr callee, int ticks, int type) { return 2; }
    }
}
