using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Reflection;
using System.Security.Principal;
using System.Threading;
using System.Windows.Forms;

/// <summary>Explorer starts one process per selected file. The first becomes the queue; the rest hand over their file and exit.</summary>
public static class Queue
{
    static readonly string Name = "FileEasy-queue-" + WindowsIdentity.GetCurrent().User.Value;

    public static int Submit(string to, string path)
    {
        using (var mutex = new Mutex(false, Name))
        {
            var giveUp = DateTime.UtcNow.AddSeconds(60);
            while (DateTime.UtcNow < giveUp)
            {
                bool host;
                try { host = mutex.WaitOne(0); } catch (AbandonedMutexException) { host = true; }
                if (host)
                {
                    return Host(to, path, mutex);
                }
                try
                {
                    using (var pipe = new NamedPipeClientStream(".", Name, PipeDirection.InOut))
                    {
                        pipe.Connect(500);
                        var w = new BinaryWriter(pipe);
                        w.Write(to); w.Write(path); w.Flush();
                        if (new BinaryReader(pipe).ReadBoolean()) return 0;
                    }
                }
                catch (IOException) { }
                catch (TimeoutException) { }
                Thread.Sleep(50);
            }
        }
        throw new FriendlyException("FileEasy is busy. Try again in a moment.");
    }

    static int Host(string to, string path, Mutex mutex)
    {
        Application.EnableVisualStyles();
        var window = new ProgressWindow();
        window.Add(to, path);
        // Step down once the work is done, so an error window left open doesn't hold up the next conversion.
        window.WorkDone += mutex.ReleaseMutex;
        new Thread(() => Listen(window)) { IsBackground = true }.Start();
        Application.Run(window);
        return window.Failed ? 1 : 0;
    }

    static void Listen(ProgressWindow window)
    {
        while (true)
        {
            try
            {
                using (var pipe = new NamedPipeServerStream(Name, PipeDirection.InOut, 1))
                {
                    pipe.WaitForConnection();
                    var r = new BinaryReader(pipe);
                    var ok = window.Add(r.ReadString(), r.ReadString());
                    var w = new BinaryWriter(pipe);
                    w.Write(ok); w.Flush();
                    pipe.WaitForPipeDrain();
                    if (!ok) return;   // finished: leave the pipe to the next queue
                }
            }
            catch (IOException) { Thread.Sleep(20); }
        }
    }
}

static class Look
{
    public static readonly Font Body = new Font("Segoe UI", 9f), Title = new Font("Segoe UI Semibold", 12f);
    public static readonly Color Quiet = Color.FromArgb(96, 96, 96);

    public static void Apply(Form f)
    {
        f.SuspendLayout();
        f.AutoScaleDimensions = new SizeF(96, 96);
        f.AutoScaleMode = AutoScaleMode.Dpi;
        f.Font = Body;
        f.BackColor = Color.White;
        f.FormBorderStyle = FormBorderStyle.FixedDialog;
        f.MaximizeBox = false;
        try { f.Icon = Icon.ExtractAssociatedIcon(Assembly.GetExecutingAssembly().Location); }
        catch (ArgumentException) { }   // started from a network share: do without
        f.StartPosition = FormStartPosition.CenterScreen;
    }
}

public class ProgressWindow : Form
{
    readonly Queue<string[]> waiting = new Queue<string[]>();
    readonly List<string> failures = new List<string>(), details = new List<string>();
    readonly CancellationTokenSource cancel = new CancellationTokenSource();
    readonly Label title = new Label { AutoEllipsis = true, Font = Look.Title }, status = new Label { AutoEllipsis = true, Font = Look.Body, ForeColor = Look.Quiet };
    readonly ProgressBar bar = new ProgressBar { Maximum = 1000 };
    readonly TextBox errors = new TextBox { Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical, Visible = false, BackColor = Color.White, BorderStyle = BorderStyle.None };
    readonly Button button = new Button { Text = "Cancel", FlatStyle = FlatStyle.System }, copy = new Button { Text = "Copy details", FlatStyle = FlatStyle.System, Visible = false };
    bool closing, finished, mayShow, compressOnly = true;
    int total, done;

    public event Action WorkDone;
    public bool Failed { get { return failures.Count > 0; } }

    public ProgressWindow()
    {
        Look.Apply(this);
        Text = "FileEasy";
        ClientSize = new Size(440, 142);
        MinimizeBox = true;
        title.SetBounds(20, 16, 400, 24);
        status.SetBounds(20, 42, 400, 20);
        bar.SetBounds(20, 68, 400, 8);
        errors.SetBounds(20, 44, 400, 136);
        button.SetBounds(330, 98, 90, 28);
        copy.SetBounds(220, 98, 100, 28);
        Controls.AddRange(new Control[] { title, status, bar, errors, copy, button });
        CancelButton = button;
        button.Click += delegate { Close(); };
        copy.Click += delegate { Clipboard.SetText(string.Join("\r\n\r\n", details)); copy.Text = "Copied"; };
        ResumeLayout(false);

        var handle = Handle;   // create it now so worker threads can post to it before the window is shown
        new Thread(Work) { IsBackground = true, Name = "worker" }.Start();
        // Quick conversions finish before this fires and never flash a window.
        var delay = new System.Windows.Forms.Timer { Interval = 600, Enabled = true };
        delay.Tick += delegate { delay.Dispose(); if (!finished) Reveal(); };
    }

    void Reveal() { mayShow = true; Visible = true; Activate(); }
    protected override void SetVisibleCore(bool value) { base.SetVisibleCore(value && mayShow); }

    /// <summary>False if this window is already on its way out.</summary>
    public bool Add(string to, string path)
    {
        lock (waiting)
        {
            if (closing) return false;
            waiting.Enqueue(new[] { to, path });
            total++;
            Monitor.Pulse(waiting);
            return true;
        }
    }

    void Work()
    {
        while (true)
        {
            string[] next;
            lock (waiting)
            {
                // Linger briefly: when many files are selected, the other processes are still starting.
                if (waiting.Count == 0 && !cancel.IsCancellationRequested) Monitor.Wait(waiting, 400);
                // After a cancel, stay until no more files come in. Otherwise the next one would start a new queue for the rest.
                if (cancel.IsCancellationRequested) while (Monitor.Wait(waiting, 1500)) { }
                if (waiting.Count == 0 || cancel.IsCancellationRequested) { closing = true; break; }
                next = waiting.Dequeue();
            }
            var file = Path.GetFileName(next[1]);
            try
            {
                var job = new Job(next[1], next[0]) { Cancel = cancel.Token };
                if (Formats.Canon(job.From) == Formats.Canon(job.To)) { done++; continue; }   // mixed selection, already the right type
                var compress = job.To == Compressor.Target;
                compressOnly &= compress;
                var plain = compress ? "Compressing" : "Converting to " + Formats.Label(job.To);
                job.OnProgress = p => Post(() => ShowProgress(p));
                job.OnStatus = s => Post(() => status.Text = s ?? plain);
                Post(() => { title.Text = file; status.Text = plain; Text = total > 1 ? "FileEasy: file " + (done + 1) + " of " + total : "FileEasy"; });
                // Each file gets its own STA thread, which Office automation needs.
                Exception error = null;
                var t = new Thread(() => { try { job.Execute(); } catch (Exception e) { error = e; } });
                t.SetApartmentState(ApartmentState.STA);
                t.IsBackground = true;
                t.Start();
                t.Join();
                if (error != null && !(error is OperationCanceledException)) Fail(file, error);
            }
            catch (Exception e) { Fail(file, e); }
            done++;
        }
        Post(Finish);
    }

    void Fail(string file, Exception e)
    {
        failures.Add(file + "\r\n" + e.Message);
        details.Add(file + "\r\n" + Program.Describe(e));
    }

    void Post(Action a) { try { BeginInvoke(a); } catch (InvalidOperationException) { } }

    void ShowProgress(double p)
    {
        var style = p < 0 ? ProgressBarStyle.Marquee : ProgressBarStyle.Continuous;
        if (bar.Style != style) bar.Style = style;
        if (p >= 0) bar.Value = (int)(Math.Min(1, p) * 1000);
    }

    void Finish()
    {
        finished = true;
        WorkDone();
        if (failures.Count == 0 || cancel.IsCancellationRequested) { Close(); return; }
        title.Text = (total == 1 ? "This file " : failures.Count + " of " + total + " files ") + (compressOnly ? "couldn't be made smaller" : total == 1 ? "wasn't converted" : "weren't converted");
        Text = "FileEasy";
        errors.Text = string.Join("\r\n\r\n", failures);
        errors.Select(0, 0);
        errors.Visible = copy.Visible = true;
        status.Visible = bar.Visible = false;
        button.Text = "Close";
        var grow = errors.Bottom + 14 - button.Top;
        Height += grow;
        button.Top += grow;
        copy.Top += grow;
        Reveal();
        button.Focus();
    }

    // Closing mid-conversion means cancel: wait for the worker to stop and clean up, then really close.
    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (!finished)
        {
            e.Cancel = true;
            title.Text = "Cancelling";
            button.Enabled = false;
            cancel.Cancel();
        }
        base.OnFormClosing(e);
    }
}

public class MainWindow : Form
{
    readonly Label title = new Label { Font = Look.Title }, text = new Label { Font = Look.Body, ForeColor = Look.Quiet };
    readonly CheckBox classic = new CheckBox { Text = "Skip \"Show more options\" and always open the full menu" };
    readonly Button main = new Button { FlatStyle = FlatStyle.System };

    public MainWindow()
    {
        Look.Apply(this);
        Text = "FileEasy";
        ClientSize = new Size(440, 176);
        title.SetBounds(20, 18, 400, 26);
        text.SetBounds(20, 48, 400, 44);
        classic.SetBounds(20, 96, 400, 22);
        main.SetBounds(310, 132, 110, 28);
        Controls.AddRange(new Control[] { title, text, classic, main });
        AcceptButton = main;
        ResumeLayout(false);
        Render();
        main.Click += delegate
        {
            try { if (Setup.Installed) { Setup.Uninstall(); Close(); } else { Setup.Install(); Render(); } }
            catch (Exception e) { MessageBox.Show(this, e.Message, "FileEasy", MessageBoxButtons.OK, MessageBoxIcon.Error); }
        };
        classic.Click += delegate
        {
            Setup.ClassicMenu = classic.Checked;
            MessageBox.Show(this, "This changes the right-click menu for everything, not just FileEasy. It takes effect after you sign out or restart Windows Explorer.", "FileEasy", MessageBoxButtons.OK, MessageBoxIcon.Information);
        };
    }

    void Render()
    {
        var on = Setup.Installed;
        title.Text = on ? "FileEasy is ready" : "Convert and compress from the right-click menu";
        text.Text = on ? "Right-click a file, choose Show more options, then Convert to or Compress. The new file appears next to the original."
                       : "Everything happens on this PC. Nothing is uploaded.";
        classic.Visible = on && Environment.OSVersion.Version.Build >= 22000;
        classic.Checked = Setup.ClassicMenu;
        main.Text = on ? "Uninstall" : "Install";
    }
}
