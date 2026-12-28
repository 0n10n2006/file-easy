import Foundation

/// Video and audio, all through FFmpeg. The same rules as src/Media.cs: keep the two in step.
enum Media {
    private struct Target {
        var copyVideo: String? = nil, copyAudio = ""     // patterns for streams that fit as they are; copyVideo nil = audio only
        var video = "", audio = "", extra = ""
        var allAudio = false, art = false
        var copySubs: String? = nil, textSubs: String? = nil   // subtitles to keep as they are; encoder for other text subtitles
    }

    private static let x264 = "libx264 -preset fast -crf 20 -pix_fmt yuv420p"
    private static let mp4Video = #"^(h264\b.*, yuvj?420p\b|hevc\b.*, yuv420p(10le)?\b)"#
    // Films decode as "5.1(side)", which libopus rejects and AAC stores in a way many players can't handle.
    private static let lossy = " -b:a:{n} {rate} -filter:a:{n} aformat=channel_layouts=7.1|5.1|stereo|mono"

    // {n} is the audio track number; {rate}, {pcm} and {flac} depend on the source, see args().
    private static let targets: [String: Target] = [
        "mp4": Target(copyVideo: mp4Video, copyAudio: "^aac", video: x264, audio: "aac" + lossy, extra: "-movflags +faststart", allAudio: true, textSubs: "mov_text"),
        "mov": Target(copyVideo: mp4Video, copyAudio: "^(aac|pcm_s(16|24)le)", video: x264, audio: "aac" + lossy, extra: "-movflags +faststart", allAudio: true, textSubs: "mov_text"),
        "mkv": Target(copyVideo: "^(h264|hevc|av1|vp8|vp9|mpeg2video)", copyAudio: "^(aac|mp3|ac3|eac3|dts|truehd|flac|opus|vorbis|pcm_s(16|24)le)", video: x264, audio: "aac" + lossy,
                      allAudio: true, copySubs: "^(subrip|ass|ssa|webvtt|hdmv_pgs_subtitle|dvd_subtitle|dvb_subtitle)", textSubs: "srt"),
        "webm": Target(copyVideo: "^(vp8|vp9|av1)", copyAudio: "^(opus|vorbis)",
                       video: "libvpx-vp9 -crf 31 -b:v 0 -deadline realtime -cpu-used 5 -row-mt 1 -tile-columns 2 -pix_fmt yuv420p", audio: "libopus" + lossy),
        // fpsmax: these containers need a constant rate, and phone or screen recordings can claim 1000 fps.
        // aresample: AVI has no timestamps, so sound that starts late or has gaps needs real silence there.
        "avi": Target(copyVideo: "", video: "mpeg4 -vtag xvid -q:v 3 -pix_fmt yuv420p -fpsmax 60", audio: "libmp3lame -q:a 2 -filter:a:{n} aresample=async=1:first_pts=0"),
        "wmv": Target(copyVideo: "", video: "wmv2 -q:v 3 -pix_fmt yuv420p -fpsmax 60", audio: "wmav2 -b:a 192k -ac 2 -ar 44100"),
        "mp3": Target(copyAudio: "^mp3", audio: "libmp3lame -q:a 2", extra: "-id3v2_version 3", art: true),
        "m4a": Target(copyAudio: "^(aac|alac)", audio: "aac" + lossy, extra: "-movflags +faststart", art: true),
        "wav": Target(audio: "pcm_s{pcm}le", extra: "-rf64 auto"),
        "flac": Target(audio: "flac -sample_fmt {flac}", art: true),
        "ogg": Target(copyAudio: "^vorbis", audio: "libvorbis -q:a 6"),
        "opus": Target(copyAudio: "^opus", audio: "libopus" + lossy),
        "aac": Target(copyAudio: "^aac", audio: "aac" + lossy),
        "wma": Target(audio: "wmav2 -b:a 192k -ac 2 -ar 44100"),
        "aiff": Target(audio: "pcm_s{pcm}be", extra: "-write_id3v2 1"),
    ]

    static let routes = [
        Route(from: words("mp4 mkv mov avi webm wmv flv m4v mpg mpeg 3gp 3g2 mts m2ts vob ogv mxf"), to: words("mp4 mkv mov webm avi wmv gif mp3 m4a wav flac"), run: convert),
        Route(from: words("mp3 wav flac m4a aac ogg oga opus wma aiff aif ac3 amr mka m4b caf ape wv"), to: words("mp3 m4a wav flac ogg opus aac wma aiff"), run: convert),
        Route(from: ["gif"], to: ["mp4", "webm", "mov"], run: convert),
        Route(from: words("mp4 mkv mov webm m4v avi wmv flv mpg mpeg 3gp 3g2 mts m2ts vob ogv mxf mp3 m4a aac ogg oga opus wma"), to: [Formats.compress], run: compress),
    ]

    private static func words(_ s: String) -> [String] { s.components(separatedBy: " ") }

    private struct Stream { let index: String, kind: String, info: String, art: Bool }
    private struct Source { var streams: [Stream] = [], seconds = 0.0, rotated = false }

    static let input = words("-hide_banner -nostdin -y -protocol_whitelist file -probesize 50M -analyzeduration 10M -i")

    private static func probe(_ job: Job, _ ffmpeg: String) throws -> Source {
        var src = Source()
        try job.run(ffmpeg, input + [job.input], allowFailure: true) { line in
            if let m = line.match(#"^\s*Stream #0:(\d+)(?:\[\w+\])?(?:\([^)]*\))?: (Video|Audio|Subtitle): (.+)"#) {
                src.streams.append(Stream(index: "0:" + m[1], kind: m[2], info: m[3], art: line.contains("(attached pic)")))
            }
            if let m = line.match(#"^\s*Duration: (\d+:\d+:\d+\.\d+)"#) { src.seconds = seconds(m[1]) }
            if line.contains("Display Matrix: rotation") { src.rotated = true }
        }
        return src
    }

    private static func seconds(_ hms: String) -> Double { hms.components(separatedBy: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) } }

    // A smaller copy in the same format. Old video formats become MP4, because they can't be made much smaller themselves.
    private static func compress(_ job: Job) throws {
        if job.from == "oga" { job.output = "out.ogg" }
        else if targets[job.from] == nil || job.from == "avi" || job.from == "wmv" { job.output = "out.mp4" }
        try convert(job)
        guard job.from == "oga" || job.from == "m4v" else { return }   // the same thing under another name
        let same = "out." + job.from
        try FileManager.default.moveItem(at: job.outURL, to: job.dir.appendingPathComponent(same))
        job.output = same
    }

    private static func container(_ job: Job) -> String { job.small ? job.outURL.pathExtension : job.to }

    private static func smallVideo(_ to: String, _ info: String) -> String {
        if to == "webm" { return "libvpx-vp9 -crf 36 -b:v 0 -deadline realtime -cpu-used 5 -row-mt 1 -tile-columns 2 -pix_fmt yuv420p" }
        let deep = info.contains("p10le")   // phone HDR. H.264 would lose its colours
        if !deep && !info.hasPrefix("hevc") { return "libx264 -preset medium -crf 26 -pix_fmt yuv420p" }
        return "libx265 -preset fast -crf 28 -x265-params log-level=error -pix_fmt " + (deep ? "yuv420p10le" : "yuv420p") + (to == "mkv" ? "" : " -tag:v hvc1")
    }

    private static func convert(_ job: Job) throws {
        let ffmpeg = try Engine.ffmpeg.ensure(job)
        let src = try probe(job, ffmpeg)
        let video = src.streams.first { $0.kind == "Video" && !$0.art }
        let hasAudio = src.streams.contains { $0.kind == "Audio" }
        if video == nil && !hasAudio { throw Friendly("This file couldn't be read. It may be damaged, or not really \(job.from.uppercased()).") }
        let audioOnly = job.to != "gif" && targets[container(job)]!.copyVideo == nil
        if !audioOnly && video == nil { throw Friendly("This file has sound but no picture.") }
        if audioOnly && !hasAudio { throw Friendly("This video has no sound.") }

        if job.to == "gif" { try gif(job, ffmpeg, src, video!); return }
        // Squeezing sound that is already near the target only makes it worse.
        if job.small && audioOnly && src.seconds > 0 && Double(Job.size(job.inURL)) * 8 / src.seconds < 160_000 { throw Compressor.alreadySmall }

        // Best result first, then without extras (subtitles, cover, further audio tracks), then re-encoding everything.
        let attempts = [args(job, src, video, true, true), args(job, src, video, true, false), args(job, src, video, false, false)]
        for i in 0..<3 {
            if i < 2 && attempts[i] == attempts[i + 1] { continue }
            do { try encode(job, ffmpeg, src, attempts[i]); return }
            catch let e as Friendly {
                if (e.details ?? "").contains("No space left on device") { throw Friendly("There isn't enough free space on the drive.", e.details) }
                if i == 2 { throw e }
            }
        }
    }

    private static func encode(_ job: Job, _ ffmpeg: String, _ src: Source, _ args: [String]) throws {
        try job.run(ffmpeg, ["-v", "error", "-stats", "-abort_on", "empty_output"] + input + [job.input] + args) { line in
            if src.seconds > 0, let m = line.match(#"time=(\d+:\d+:\d+\.\d+)"#) { job.onProgress(min(1, seconds(m[1]) / src.seconds)) }
        }
    }

    private static func args(_ job: Job, _ src: Source, _ video: Stream?, _ copy: Bool, _ extras: Bool) -> [String] {
        let small = job.small, container = container(job), to = targets[container]!
        var args: [String] = []
        func add(_ s: String) { args += words(s) }

        if let wanted = to.copyVideo, let video {
            // AVI has no real timestamps to copy, and few players honour rotation in MKV.
            let fits = copy && !small && wanted != "" && video.info.has(wanted) && job.from != "avi" && !(src.rotated && job.to == "mkv")
            add("-map \(video.index) -c:v " + (fits ? "copy" : small ? smallVideo(container, video.info) : to.video))
            if !fits { args += ["-vf", clean(job, video, keepHdr: small && container != "webm") + ",scale=trunc(iw*sar/2)*2:trunc(ih/2)*2,setsar=1"] }
            else if video.info.hasPrefix("hevc") && job.to != "mkv" { add("-tag:v hvc1") }   // Apple players need this tag
        }

        let audio = Array(src.streams.filter { $0.kind == "Audio" }.prefix(to.allAudio && extras ? 99 : 1))
        for (i, a) in audio.enumerated() {
            let hiRes = a.info.has(#"^(?!amr).*, (s32p?|flt|dbl)\b"#), plain = a.info.has(#", (mono|stereo|[12] channels)\b"#)
            var encode = to.audio
            for (key, value) in ["{rate}": small ? plain ? "128k" : "320k" : plain ? "192k" : "384k", "{n}": String(i), "{pcm}": hiRes ? "24" : "16", "{flac}": hiRes ? "s32" : "s16"] {
                encode = encode.replacingOccurrences(of: key, with: value)
            }
            var keep = copy && to.copyAudio != "" && a.info.has(to.copyAudio)
            if small {
                encode = encode.replacingOccurrences(of: "libmp3lame -q:a 2", with: "libmp3lame -b:a 128k").replacingOccurrences(of: "libvorbis -q:a 6", with: "libvorbis -q:a 4")
                    .replacingOccurrences(of: "wmav2 -b:a 192k", with: "wmav2 -b:a 128k")
                let rate = Int(a.info.match(#", (\d+) kb/s"#)?[1] ?? "") ?? 0
                keep = keep && to.copyVideo != nil && !a.info.has("^(pcm|flac|truehd|dts)") && rate <= (plain ? 160 : 400)
            }
            add("-map \(a.index) -c:a:\(i) " + (keep ? "copy" : encode))
        }

        if extras {
            if to.art, let art = src.streams.first(where: { $0.art && $0.info.has("^(mjpeg|png)") }) { add("-map \(art.index) -c:v copy -disposition:v attached_pic") }
            var n = 0
            if let encoder = to.textSubs {
                for s in src.streams where s.kind == "Subtitle" {
                    let keep = to.copySubs != nil && s.info.has(to.copySubs!)
                    if keep || s.info.has("^(subrip|ass|ssa|webvtt|mov_text|text)") { add("-map \(s.index) -c:s:\(n) " + (keep ? "copy" : encoder)); n += 1 }
                }
            }
        }

        // Ogg files keep their tags on the audio stream instead of the file.
        if job.from.has("^(ogg|oga|ogv|opus)$") && !audio.isEmpty { add("-map_metadata 0:s:a:0") }
        if to.extra != "" { add(to.extra) }
        return args + [job.output]
    }

    // Removes interlacing, and turns HDR into normal colours.
    private static func clean(_ job: Job, _ video: Stream, keepHdr: Bool = false) -> String {
        let f = job.from == "gif" ? "null" : "bwdif=mode=send_frame:deint=interlaced"
        guard !keepHdr && video.info.has("bt2020nc/bt2020/(arib-std-b67|smpte2084)") else { return f }
        return f + ",zscale=t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv"
    }

    // Two passes, because doing it in one holds every frame in memory.
    private static func gif(_ job: Job, _ ffmpeg: String, _ src: Source, _ video: Stream) throws {
        let fit = #"min(1\,640/max(iw*sar\,ih))"#
        let frames = clean(job, video) + #",fps=min(15\,source_fps),scale=iw*sar*"# + fit + ":ih*" + fit + ":flags=lanczos,setsar=1"
        try encode(job, ffmpeg, src, ["-map", video.index, "-vf", frames + ",palettegen=stats_mode=diff", "-update", "1", "palette.png"])
        try encode(job, ffmpeg, src, ["-i", "palette.png", "-filter_complex",
            "[\(video.index)]\(frames)[v];[v][1:v]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle", job.output])
    }
}
