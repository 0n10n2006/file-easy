using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using Windows.Data.Pdf;
using Windows.Foundation;
using Windows.Storage;
using Windows.Storage.Streams;

public static class Images
{
    static readonly string[] Raw = { "dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf" };
    static readonly string[] Animated = { "gif", "webp" };
    static readonly string[] Lossy = { "jpg", "webp", "heic", "avif", "dng" };

    public static readonly Route[] Routes = {
        new Route {
            From = new[] { "png", "jpg", "jpeg", "jfif", "webp", "gif", "bmp", "tif", "tiff", "heic", "heif", "avif", "jxl", "ico", "svg",
                "psd", "tga", "dds", "exr", "hdr", "ppm", "pgm", "pbm", "qoi", "jp2", "pcx" }.Concat(Raw).ToArray(),
            To = new[] { "jpg", "png", "webp", "avif", "pdf", "gif", "tif", "bmp", "ico", "jxl" },
            Run = Convert },
        new Route { From = new[] { "pdf" }, To = new[] { "png", "jpg" }, Run = RenderPdf },
    };

    static void Convert(Job job)
    {
        var magick = Engine.Magick.Ensure(job);
        var format = Detect(job.InPath, job.From);
        var input = format + ":" + job.In;
        // -ping skips decoding the pixels, but these two readers then miss the colour profile as well.
        var ping = format == "webp" || format == "jxl" ? "+ping" : "-ping";
        var probe = job.Run(magick, new[] { "identify", ping, "-format", "%w %h %[profile:icc]\n", format == "ico" ? input : input + "[0]" })
            .Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries).Select(l => l.Split(new[] { ' ' }, 3)).ToList();
        if (probe.Count == 0) throw new FriendlyException("The picture is empty or damaged.");

        // Icons hold the same picture in several sizes, so take the largest.
        var sizes = probe.Select(p => Math.Max(int.Parse(p[0]), int.Parse(p[1]))).ToList();
        int size = sizes.Max(), frame = sizes.IndexOf(size);
        if (job.To == "webp" && size > 16383) throw new FriendlyException("This picture is too large for WEBP, which stops at 16383 pixels. Try PNG or JPG.");

        var args = new List<string> { "-limit", "disk", "8GiB", "-define", "dng:use-camera-wb=true" };
        if (format == "rsvg")
        {
            // Drawings have no pixel size of their own, so small ones are drawn large enough to be useful.
            var scale = Math.Max(1.0, 2048.0 / size);
            size = (int)(size * scale);
            args.AddRange(new[] { "-background", "none", "-density", (96 * scale).ToString("0.##", CultureInfo.InvariantCulture) });
        }
        bool animation = Animated.Contains(format) && Animated.Contains(job.To);
        bool pages = format == "tif" && job.To == "pdf";
        args.Add(animation || pages ? input : input + "[" + frame + "]");
        if (Animated.Contains(format)) args.Add("-coalesce");
        args.Add("-auto-orient");

        // OpenEXR stores linear light, but ImageMagick doesn't mark it as such and the result would be too dark.
        if (format == "exr") args.AddRange(new[] { "-set", "colorspace", "RGB" });
        // Everything ends up as plain sRGB, which looks right in every program. -colorspace alone would ignore the profile.
        // The sRGB.icc that comes with ImageMagick is a "make it prettier" variant that shifts ordinary photos; Windows' one is exact.
        if (probe[frame][2].Trim() != "")
            args.AddRange(new[] { "-profile", Path.Combine(Environment.SystemDirectory, @"spool\drivers\color\sRGB Color Space Profile.icm"), "+profile", "icc" });
        args.AddRange(new[] { "-colorspace", "sRGB" });
        if (!animation) args.Add("+repage");
        if (!new[] { "png", "tif", "jxl" }.Contains(job.To)) args.AddRange(new[] { "-depth", "8" });
        if (new[] { "jpg", "bmp", "pdf" }.Contains(job.To)) args.AddRange(new[] { "-background", "white", "-alpha", "remove", "-alpha", "off" });

        switch (job.To)
        {
            case "png": args.AddRange(new[] { "-quality", "45" }); break;   // still lossless: 4 = zip level (the default takes 6x longer), 5 = filter
            case "jpg": case "jxl": args.AddRange(new[] { "-quality", "92" }); break;
            case "webp": args.AddRange(new[] { "-quality", "90" }); break;
            case "avif": args.AddRange(new[] { "-quality", "80" }); break;
            case "gif": if (animation) args.AddRange(new[] { "-layers", "optimize" }); break;
            case "tif": args.AddRange(new[] { "-compress", "lzw" }); break;
            case "pdf":
                args.AddRange(new[] { "-compress", Lossy.Contains(format) ? "jpeg" : "zip", "-quality", "92" });
                // Scans know their paper size. Anything else is made to fit a normal page.
                if (format != "tif") args.AddRange(new[] { "-units", "PixelsPerInch", "-density", Math.Max(96, size / 11).ToString() });
                break;
            case "ico":
                var icons = new[] { 256, 128, 64, 48, 32, 16 };
                var top = icons.Last(i => i >= Math.Min(256, size));
                var square = top + "x" + top;
                args.AddRange(new[] { "-alpha", "set", "-background", "none", "-resize", square, "-gravity", "center", "-extent", square,
                    "-define", "icon:auto-resize=" + string.Join(",", icons.Where(i => i <= top)) });
                break;
        }
        args.Add(job.Out);
        job.Run(magick, args.ToArray());
    }

    // File names lie (a .jpg from the web is often WEBP), so look at the content. ImageMagick's own detection is
    // not used because it would also accept script-like formats that can read other files.
    internal static string Detect(string path, string from)
    {
        var b = new byte[16];
        using (var f = File.OpenRead(path)) f.Read(b, 0, b.Length);
        var s = Encoding.GetEncoding(28591).GetString(b);
        var raw = Raw.Contains(from);
        Func<string, bool> at0 = p => s.StartsWith(p, StringComparison.Ordinal);

        if (at0("\x89PNG")) return "png";
        if (at0("\xFF\xD8\xFF")) return "jpg";
        if (at0("GIF8")) return "gif";
        if (at0("RIFF") && s.Substring(8, 4) == "WEBP") return "webp";
        if (s.Substring(4, 4) == "ftyp" && !raw) return s.Substring(8, 3) == "avi" ? "avif" : "heic";
        if ((at0("II*\0") || at0("MM\0*") || at0("II+\0") || at0("MM\0+")) && !raw) return "tif";
        if (at0("\xFF\x0A") || s.Substring(4, 4) == "JXL ") return "jxl";
        if (s.Substring(4, 4) == "jP  ") return "jp2";
        if (at0("8BPS")) return "psd";
        if (at0("DDS ")) return "dds";
        if (at0("qoif")) return "qoi";
        if (at0("BM")) return "bmp";
        if (raw) return "dng";   // one reader handles every camera brand
        switch (from)
        {
            case "jpeg": case "jfif": return "jpg";
            case "tiff": return "tif";
            case "heif": return "heic";
            case "svg": return "rsvg";   // plain "svg" would hand over to Inkscape if it is installed, which opens linked files
            default: return from;
        }
    }

    /// <summary>PDF pages to pictures at 200 dpi with the renderer built into Windows.</summary>
    static void RenderPdf(Job job)
    {
        using (var file = Finish(job, FileRandomAccessStream.OpenAsync(job.InPath, FileAccessMode.Read)))
        {
            PdfDocument pdf;
            try { pdf = Finish(job, PdfDocument.LoadFromStreamAsync(file)); }
            catch (OperationCanceledException) { throw; }
            catch (Exception e)
            {
                if (e.HResult == unchecked((int)0x8007052B)) throw new FriendlyException("This PDF is protected with a password. Save a copy without the password and try again.");
                throw new FriendlyException("This PDF couldn't be opened. It may be damaged.", e.Message);
            }
            var count = pdf.PageCount;
            if (count == 0) throw new FriendlyException("This PDF has no pages.");
            // Windows multiplies the size it is asked for by the display scaling (125%, 150%...). Undo that.
            double screen;
            using (var g = System.Drawing.Graphics.FromHwnd(IntPtr.Zero)) screen = g.DpiX / 96;
            for (uint i = 0; i < count; i++)
            {
                var path = count == 1 ? job.OutPath
                    : Path.Combine(job.OutDir, "page-" + (i + 1).ToString("D" + count.ToString().Length) + "." + job.To);
                using (var page = pdf.GetPage(i))
                using (var image = Finish(job, FileRandomAccessStream.OpenAsync(path, FileAccessMode.ReadWrite, StorageOpenOptions.None, FileOpenDisposition.CreateAlways)))
                {
                    // Sizes are in 1/96 inch. Poster-sized pages are capped to keep memory use sane.
                    var scale = Math.Min(200 / 96.0, 10000 / Math.Max(page.Size.Width, page.Size.Height));
                    var options = new PdfPageRenderOptions { DestinationWidth = (uint)Math.Max(1, Math.Round(page.Size.Width * scale / screen)) };
                    if (job.To == "jpg") options.BitmapEncoderId = new Guid("1a34f5c1-4a5a-46dc-b644-1f4567e7a676");   // Windows' JPEG encoder
                    var render = page.RenderToStreamAsync(image, options);
                    Wait(job, render);
                    render.GetResults();
                }
                job.OnProgress((i + 1.0) / count);
            }
        }
    }

    // The usual await/AsTask helpers need the Windows SDK to compile against. These don't.
    static T Finish<T>(Job job, IAsyncOperation<T> op) { Wait(job, op); return op.GetResults(); }

    static void Wait(Job job, IAsyncInfo op)
    {
        while (op.Status == AsyncStatus.Started)
        {
            if (job.Cancel.IsCancellationRequested) op.Cancel();
            Thread.Sleep(5);
        }
        job.Cancel.ThrowIfCancellationRequested();
    }
}
