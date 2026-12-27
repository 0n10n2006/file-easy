using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

/// <summary>The "Compress" entry: a smaller copy in the same format. Video and audio are in Media.cs.</summary>
public static class Compressor
{
    public const string Target = "compress";

    public static readonly Route[] Routes = {
        new Route { From = new[] { "jpg", "jpeg", "jfif", "png", "webp", "gif", "tif", "tiff" }, To = new[] { Target }, Run = Picture },
        new Route { From = new[] { "pdf" }, To = new[] { Target }, Run = Pdf },
        new Route { From = new[] { "docx", "docm", "pptx", "pptm", "ppsx", "xlsx", "xlsm" }, To = new[] { Target }, Run = Office },
    };

    public static FriendlyException AlreadySmall()
    {
        return new FriendlyException("It is already well compressed, so no copy was made.");
    }

    static void Picture(Job job)
    {
        if (!Shrink(job, Engine.Magick.Ensure(job), job.In, job.Out, new string[0]))
            throw new FriendlyException("This file is damaged, or it isn't really " + job.From.ToUpperInvariant() + ".");
    }

    // False if it isn't one of the formats below. Pixel size, colour profile, orientation and photo details stay as they are.
    static bool Shrink(Job job, string magick, string input, string output, string[] resize)
    {
        var format = Images.Detect(Path.Combine(job.Dir, input), Path.GetExtension(input).TrimStart('.'));
        string from = format + ":" + input, to = format + ":" + output;
        Action<string[]> run = how => job.Run(magick, new[] { "-limit", "disk", "8GiB", from }.Concat(resize).Concat(how).Concat(new[] { to }).ToArray());
        switch (format)
        {
            case "jpg":
                int quality;
                if (!int.TryParse(job.Run(magick, new[] { "identify", "-ping", "-format", "%Q", from }).Trim(), out quality) || quality < 1) quality = 80;
                run(new[] { "-quality", Math.Min(80, quality).ToString(), "-sampling-factor", "4:2:0", "-interlace", "Plane" });
                return true;
            case "webp":
                run(new[] { "-coalesce", "-quality", "75" });
                return true;
            case "gif":
                run(new[] { "-coalesce", "-dither", "Riemersma", "-colors", "128", "-fuzz", "2%", "-layers", "optimize" });
                return true;
            case "tif":
                run(new[] { "-compress", "zip" });   // lossless
                return true;
            case "png":
                var header = Encoding.GetEncoding(28591).GetString(File.ReadAllBytes(Path.Combine(job.Dir, input)));
                if (header.Substring(0, Math.Max(0, header.IndexOf("IDAT", StringComparison.Ordinal))).Contains("acTL"))
                    throw new FriendlyException("This is an animated PNG, which FileEasy can't compress.");
                var best = new[] { "-define", "png:compression-level=9", "-define", "png:compression-filter=5" };
                // 256 colours are a third of the size and look the same, except in soft transparency and some fine gradients.
                if (job.Run(magick, new[] { "identify", "-format", "%[opaque]", from }).Trim().Equals("True", StringComparison.OrdinalIgnoreCase))
                {
                    run(new[] { "-dither", "Riemersma", "-colors", "256", "-define", "png:compression-level=9" });
                    double likeness;   // 1 is identical, and every 0.1 is 12 dB
                    var compare = new[] { from }.Concat(resize).Concat(new[] { to, "-metric", "PSNR", "-compare", "-format", "%[distortion]", "info:" });
                    if (double.TryParse(job.Run(magick, compare.ToArray()).Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out likeness) && likeness >= 0.267) return true;
                }
                run(best);
                return true;
            default: return false;
        }
    }

    static void Pdf(Job job)
    {
        Documents.CheckFile(job);
        if (Encoding.GetEncoding(28591).GetString(File.ReadAllBytes(job.InPath)).Contains("/ByteRange")) throw Signed();
        var mutool = Engine.MuPdf.Ensure(job);
        var args = new List<string> { "clean", "-gggg", "-z", "-f", "-i", "-e", "100", "-Z", "-m", "--structure=keep" };
        // Black-and-white scans are left alone: they are tiny already, and any loss shows in the letters.
        foreach (var kind in new[] { "--color-", "--gray-" })
            args.AddRange(new[] { kind + "image-subsample-method", "bicubic", kind + "image-subsample-dpi", "240,200",
                kind + "lossy-image-recompress-method", "jpeg:75", kind + "lossless-image-recompress-method", "jpeg:80" });
        job.Run(mutool, args.Concat(new[] { job.In, job.Out }).ToArray());
        // A damaged file gets repaired silently, so make sure nothing went missing.
        Func<string, string> pages = f => job.Run(mutool, new[] { "show", f, "trailer/Root/Pages/Count" }).Trim();
        if (pages(job.In) != pages(job.Out)) throw new FriendlyException("This PDF is damaged, so it can't be compressed safely.");
    }

    // Office files are zip archives. Pictures are nearly always what makes them big.
    static void Office(Job job)
    {
        Documents.CheckFile(job);
        try
        {
            using (var source = ZipFile.OpenRead(job.InPath))
            using (var result = ZipFile.Open(job.OutPath, ZipArchiveMode.Create))
            {
                if (source.Entries.Any(e => e.FullName.StartsWith("_xmlsignatures/", StringComparison.OrdinalIgnoreCase))) throw Signed();
                int done = 0;
                foreach (var entry in source.Entries)
                {
                    job.Cancel.ThrowIfCancellationRequested();
                    var copy = result.CreateEntry(entry.FullName, CompressionLevel.Optimal);
                    copy.LastWriteTime = entry.LastWriteTime;
                    using (var to = copy.Open())
                    using (var from = SmallerPicture(job, entry) ?? entry.Open()) from.CopyTo(to);
                    job.OnProgress((double)++done / source.Entries.Count);
                }
            }
        }
        catch (InvalidDataException e) { throw new FriendlyException("This file is damaged, or it isn't really " + job.From.ToUpperInvariant() + ".", e.Message); }
    }

    static Stream SmallerPicture(Job job, ZipArchiveEntry entry)
    {
        var name = Regex.Match(entry.FullName, @"/media/[^/]+\.(jpe?g|png)$", RegexOptions.IgnoreCase);
        if (!name.Success || entry.Length < 50000) return null;
        string before = "picture." + name.Groups[1].Value.ToLowerInvariant(), after = "small-" + before;
        entry.ExtractToFile(Path.Combine(job.Dir, before), true);
        var magick = Engine.Magick.Ensure(job);   // outside the try: a failed download must be reported
        // 2560 pixels fill a whole slide on a large screen.
        try { if (!Shrink(job, magick, before, after, new[] { "-resize", "2560x2560>" })) return null; }
        catch (FriendlyException) { return null; }   // an odd picture stays as it is
        var small = File.ReadAllBytes(Path.Combine(job.Dir, after));
        return small.Length > 0 && small.Length < entry.Length ? new MemoryStream(small) : null;
    }

    static FriendlyException Signed()
    {
        return new FriendlyException("This file is digitally signed. Compressing it would break the signature.");
    }
}
