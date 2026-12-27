using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;

/// <summary>Video and audio, all through FFmpeg.</summary>
public static class Media
{
    class Target
    {
        public string CopyVideo, CopyAudio = "";    // regexes for streams that fit as they are; CopyVideo null = audio only
        public string Video = "", Audio = "", Extra = "";
        public bool AllAudio, Art;
        public string CopySubs, TextSubs;           // regex of subtitles to keep as is; encoder for other text subtitles
    }

    const string X264 = "libx264 -preset fast -crf 20 -pix_fmt yuv420p";
    const string Mp4Video = @"^(h264\b.*, yuvj?420p\b|hevc\b.*, yuv420p(10le)?\b)";
    // Films decode as "5.1(side)", which libopus rejects and AAC stores in a way many players can't handle.
    const string Lossy = " -b:a:{n} {rate} -filter:a:{n} aformat=channel_layouts=7.1|5.1|stereo|mono";

    // {n} is the audio track number; {rate}, {pcm} and {flac} depend on the source, see Args().
    static readonly Dictionary<string, Target> Targets = new Dictionary<string, Target> {
        {"mp4", new Target { CopyVideo = Mp4Video, CopyAudio = "^aac", Video = X264, Audio = "aac" + Lossy, Extra = "-movflags +faststart", AllAudio = true, TextSubs = "mov_text" }},
        {"mov", new Target { CopyVideo = Mp4Video, CopyAudio = "^(aac|pcm_s(16|24)le)", Video = X264, Audio = "aac" + Lossy, Extra = "-movflags +faststart", AllAudio = true, TextSubs = "mov_text" }},
        {"mkv", new Target { CopyVideo = "^(h264|hevc|av1|vp8|vp9|mpeg2video)", CopyAudio = "^(aac|mp3|ac3|eac3|dts|truehd|flac|opus|vorbis|pcm_s(16|24)le)", Video = X264, Audio = "aac" + Lossy,
            AllAudio = true, CopySubs = "^(subrip|ass|ssa|webvtt|hdmv_pgs_subtitle|dvd_subtitle|dvb_subtitle)", TextSubs = "srt" }},
        {"webm", new Target { CopyVideo = "^(vp8|vp9|av1)", CopyAudio = "^(opus|vorbis)", Audio = "libopus" + Lossy,
            Video = "libvpx-vp9 -crf 31 -b:v 0 -deadline realtime -cpu-used 5 -row-mt 1 -tile-columns 2 -pix_fmt yuv420p" }},
        // fpsmax: these containers need a constant rate, and phone or screen recordings can claim 1000 fps.
        // aresample: AVI has no timestamps, so sound that starts late or has gaps needs real silence there.
        {"avi", new Target { CopyVideo = "", Video = "mpeg4 -vtag xvid -q:v 3 -pix_fmt yuv420p -fpsmax 60", Audio = "libmp3lame -q:a 2 -filter:a:{n} aresample=async=1:first_pts=0" }},
        {"wmv", new Target { CopyVideo = "", Video = "wmv2 -q:v 3 -pix_fmt yuv420p -fpsmax 60", Audio = "wmav2 -b:a 192k -ac 2 -ar 44100" }},
        {"mp3", new Target { CopyAudio = "^mp3", Audio = "libmp3lame -q:a 2", Extra = "-id3v2_version 3", Art = true }},
        {"m4a", new Target { CopyAudio = "^(aac|alac)", Audio = "aac" + Lossy, Extra = "-movflags +faststart", Art = true }},
        {"wav", new Target { Audio = "pcm_s{pcm}le", Extra = "-rf64 auto" }},
        {"flac", new Target { Audio = "flac -sample_fmt {flac}", Art = true }},
        {"ogg", new Target { CopyAudio = "^vorbis", Audio = "libvorbis -q:a 6" }},
        {"opus", new Target { CopyAudio = "^opus", Audio = "libopus" + Lossy }},
        {"aac", new Target { CopyAudio = "^aac", Audio = "aac" + Lossy }},
        {"wma", new Target { Audio = "wmav2 -b:a 192k -ac 2 -ar 44100" }},
        {"aiff", new Target { Audio = "pcm_s{pcm}be", Extra = "-write_id3v2 1" }},
    };

    public static readonly Route[] Routes = {
        new Route {
            From = "mp4 mkv mov avi webm wmv flv m4v mpg mpeg 3gp 3g2 mts m2ts vob ogv mxf".Split(' '),
            To = "mp4 mkv mov webm avi wmv gif mp3 m4a wav flac".Split(' '), Run = Convert },
        new Route {
            From = "mp3 wav flac m4a aac ogg oga opus wma aiff aif ac3 amr mka m4b caf ape wv".Split(' '),
            To = "mp3 m4a wav flac ogg opus aac wma aiff".Split(' '), Run = Convert },
        new Route { From = new[] { "gif" }, To = new[] { "mp4", "webm", "mov" }, Run = Convert },
        new Route {
            From = "mp4 mkv mov webm m4v avi wmv flv mpg mpeg 3gp 3g2 mts m2ts vob ogv mxf mp3 m4a aac ogg oga opus wma".Split(' '),
            To = new[] { Compressor.Target }, Run = Compress },
    };

    class Stream { public string Index, Kind, Info; public bool Art; }

    class Source { public List<Stream> Streams = new List<Stream>(); public double Seconds; public bool Rotated; }

    static readonly string[] Input = "-hide_banner -nostdin -y -protocol_whitelist file -probesize 50M -analyzeduration 10M -i".Split(' ');

    static Source Probe(Job job, string ffmpeg)
    {
        var src = new Source();
        job.Run(ffmpeg, Input.Concat(new[] { job.In }).ToArray(), line =>
        {
            var m = Regex.Match(line, @"^\s*Stream #0:(\d+)(?:\[\w+\])?(?:\([^)]*\))?: (Video|Audio|Subtitle): (.+)");
            if (m.Success)
                src.Streams.Add(new Stream { Index = "0:" + m.Groups[1].Value, Kind = m.Groups[2].Value, Info = m.Groups[3].Value, Art = line.Contains("(attached pic)") });
            m = Regex.Match(line, @"^\s*Duration: (\d+:\d+:\d+\.\d+)");
            if (m.Success) src.Seconds = Seconds(m.Groups[1].Value);
            if (line.Contains("Display Matrix: rotation")) src.Rotated = true;
        }, allowFailure: true);
        return src;
    }

    static double Seconds(string hms)
    {
        return hms.Split(':').Aggregate(0.0, (sum, part) => sum * 60 + double.Parse(part, CultureInfo.InvariantCulture));
    }

    // A smaller copy in the same format. Old video formats become MP4, because they can't be made much smaller themselves.
    static void Compress(Job job)
    {
        if (job.From == "oga") job.Out = "out.ogg";
        else if (!Targets.ContainsKey(job.From) || job.From == "avi" || job.From == "wmv") job.Out = "out.mp4";
        Convert(job);
        if (job.From != "oga" && job.From != "m4v") return;   // the same thing under another name
        File.Move(job.OutPath, Path.Combine(job.Dir, "out." + job.From));
        job.Out = "out." + job.From;
    }

    static string Container(Job job) { return job.To == Compressor.Target ? Path.GetExtension(job.Out).TrimStart('.') : job.To; }

    static string SmallVideo(string to, string info)
    {
        if (to == "webm") return "libvpx-vp9 -crf 36 -b:v 0 -deadline realtime -cpu-used 5 -row-mt 1 -tile-columns 2 -pix_fmt yuv420p";
        var deep = info.Contains("p10le");   // phone HDR. H.264 would lose its colours
        if (!deep && !info.StartsWith("hevc")) return "libx264 -preset medium -crf 26 -pix_fmt yuv420p";
        return "libx265 -preset fast -crf 28 -x265-params log-level=error -pix_fmt " + (deep ? "yuv420p10le" : "yuv420p") + (to == "mkv" ? "" : " -tag:v hvc1");
    }

    static void Convert(Job job)
    {
        var ffmpeg = Engine.FFmpeg.Ensure(job);
        var src = Probe(job, ffmpeg);
        var video = src.Streams.FirstOrDefault(s => s.Kind == "Video" && !s.Art);
        var hasAudio = src.Streams.Any(s => s.Kind == "Audio");
        if (video == null && !hasAudio) throw new FriendlyException("This file couldn't be read. It may be damaged, or not really " + job.From.ToUpperInvariant() + ".");
        if (job.To == "gif" || Targets[Container(job)].CopyVideo != null)
        {
            if (video == null) throw new FriendlyException("This file has sound but no picture.");
        }
        else if (!hasAudio) throw new FriendlyException("This video has no sound.");

        if (job.To == "gif") { Gif(job, ffmpeg, src, video); return; }
        // Squeezing sound that is already near the target only makes it worse.
        if (job.To == Compressor.Target && Targets[Container(job)].CopyVideo == null && src.Seconds > 0
            && new FileInfo(job.InPath).Length * 8 / src.Seconds < 160000) throw Compressor.AlreadySmall();

        // Best result first, then without extras (subtitles, cover, further audio tracks), then re-encoding everything.
        var attempts = new[] { Args(job, src, video, true, true), Args(job, src, video, true, false), Args(job, src, video, false, false) };
        for (int i = 0; ; i++)
        {
            if (i < 2 && attempts[i].SequenceEqual(attempts[i + 1])) continue;
            try { Encode(job, ffmpeg, src, attempts[i]); return; }
            catch (FriendlyException e)
            {
                if ((e.Details ?? "").Contains("No space left on device")) throw new FriendlyException("There isn't enough free space on the drive.", e.Details);
                if (i == 2) throw;
            }
        }
    }

    static void Encode(Job job, string ffmpeg, Source src, IEnumerable<string> args)
    {
        var all = new[] { "-v", "error", "-stats", "-abort_on", "empty_output" }.Concat(Input).Concat(new[] { job.In }).Concat(args);
        job.Run(ffmpeg, all.ToArray(), line =>
        {
            var m = Regex.Match(line, @"time=(\d+:\d+:\d+\.\d+)");
            if (m.Success && src.Seconds > 0) job.OnProgress(Math.Min(1, Seconds(m.Groups[1].Value) / src.Seconds));
        });
    }

    static List<string> Args(Job job, Source src, Stream video, bool copy, bool extras)
    {
        var small = job.To == Compressor.Target;
        var container = Container(job);
        var to = Targets[container];
        var args = new List<string>();
        Action<string> add = s => args.AddRange(s.Split(' '));

        if (to.CopyVideo != null)
        {
            // AVI has no real timestamps to copy, and few players honour rotation in MKV.
            var fits = copy && !small && to.CopyVideo != "" && Regex.IsMatch(video.Info, to.CopyVideo) && job.From != "avi" && !(src.Rotated && job.To == "mkv");
            add("-map " + video.Index + " -c:v " + (fits ? "copy" : small ? SmallVideo(container, video.Info) : to.Video));
            if (!fits) { args.Add("-vf"); args.Add(Clean(job, video, small && container != "webm") + ",scale=trunc(iw*sar/2)*2:trunc(ih/2)*2,setsar=1"); }
            else if (video.Info.StartsWith("hevc") && job.To != "mkv") add("-tag:v hvc1");   // Apple players need this tag
        }

        var audio = src.Streams.Where(s => s.Kind == "Audio").Take(to.AllAudio && extras ? 99 : 1).ToList();
        for (int i = 0; i < audio.Count; i++)
        {
            var info = audio[i].Info;
            var hiRes = Regex.IsMatch(info, @"^(?!amr).*, (s32p?|flt|dbl)\b");
            var plain = Regex.IsMatch(info, @", (mono|stereo|[12] channels)\b");
            var encode = to.Audio.Replace("{rate}", small ? plain ? "128k" : "320k" : plain ? "192k" : "384k")
                .Replace("{n}", i.ToString()).Replace("{pcm}", hiRes ? "24" : "16").Replace("{flac}", hiRes ? "s32" : "s16");
            var keep = copy && to.CopyAudio != "" && Regex.IsMatch(info, to.CopyAudio);
            if (small)
            {
                encode = encode.Replace("libmp3lame -q:a 2", "libmp3lame -b:a 128k").Replace("libvorbis -q:a 6", "libvorbis -q:a 4").Replace("wmav2 -b:a 192k", "wmav2 -b:a 128k");
                var rate = Regex.Match(info, @", (\d+) kb/s");
                keep &= to.CopyVideo != null && !Regex.IsMatch(info, "^(pcm|flac|truehd|dts)") && !(rate.Success && int.Parse(rate.Groups[1].Value) > (plain ? 160 : 400));
            }
            add("-map " + audio[i].Index + " -c:a:" + i + " " + (keep ? "copy" : encode));
        }

        if (extras)
        {
            var art = to.Art ? src.Streams.FirstOrDefault(s => s.Art && Regex.IsMatch(s.Info, "^(mjpeg|png)")) : null;
            if (art != null) add("-map " + art.Index + " -c:v copy -disposition:v attached_pic");
            int n = 0;
            foreach (var s in src.Streams.Where(s => s.Kind == "Subtitle" && to.TextSubs != null))
            {
                var keep = to.CopySubs != null && Regex.IsMatch(s.Info, to.CopySubs);
                if (keep || Regex.IsMatch(s.Info, "^(subrip|ass|ssa|webvtt|mov_text|text)"))
                    add("-map " + s.Index + " -c:s:" + n++ + " " + (keep ? "copy" : to.TextSubs));
            }
        }

        // Ogg files keep their tags on the audio stream instead of the file.
        if (Regex.IsMatch(job.From, "^(ogg|oga|ogv|opus)$") && audio.Count > 0) add("-map_metadata 0:s:a:0");
        if (to.Extra != "") add(to.Extra);
        args.Add(job.Out);
        return args;
    }

    // Removes interlacing, and turns HDR into normal colours.
    static string Clean(Job job, Stream video, bool keepHdr = false)
    {
        var f = job.From == "gif" ? "null" : "bwdif=mode=send_frame:deint=interlaced";
        if (!keepHdr && Regex.IsMatch(video.Info, "bt2020nc/bt2020/(arib-std-b67|smpte2084)"))
            f += ",zscale=t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv";
        return f;
    }

    // Two passes, because doing it in one holds every frame in memory.
    static void Gif(Job job, string ffmpeg, Source src, Stream video)
    {
        const string fit = @"min(1\,640/max(iw*sar\,ih))";
        var frames = Clean(job, video) + @",fps=min(15\,source_fps),scale=iw*sar*" + fit + ":ih*" + fit + ":flags=lanczos,setsar=1";
        Encode(job, ffmpeg, src, new[] { "-map", video.Index, "-vf", frames + ",palettegen=stats_mode=diff", "-update", "1", "palette.png" });
        Encode(job, ffmpeg, src, new[] { "-i", "palette.png", "-filter_complex",
            "[" + video.Index + "]" + frames + "[v];[v][1:v]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle", job.Out });
    }
}
