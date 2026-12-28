import AppKit
import ImageIO
import Quartz
import UniformTypeIdentifiers

/// Pictures use macOS' own ImageIO. FFmpeg fills the gaps: writing webp, and reading a few old formats.
enum Images {
    static let raw = ["dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf"]
    private static let system: [String: String] = ["jpg": "public.jpeg", "png": "public.png", "heic": "public.heic", "avif": "public.avif", "jxl": "public.jpeg-xl",
                                                   "gif": "com.compuserve.gif", "tif": "public.tiff", "bmp": "com.microsoft.bmp"]
    private static let writable = Set(CGImageDestinationCopyTypeIdentifiers() as! [String]), readable = Set(CGImageSourceCopyTypeIdentifiers() as! [String])
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    static let routes: [Route] = [
        // What this version of macOS can write or read differs, so ask.
        Route(from: ["png", "jpg", "jpeg", "jfif", "webp", "gif", "bmp", "tif", "tiff", "heic", "heif", "avif", "ico", "svg",
                     "psd", "tga", "dds", "exr", "hdr", "ppm", "pgm", "pbm", "qoi", "jp2", "pcx"] + raw + (readable.contains("public.jpeg-xl") ? ["jxl"] : []),
              to: ["jpg", "png", "heic", "webp", "avif", "pdf", "gif", "tif", "bmp", "ico", "jxl"].filter { system[$0] == nil || writable.contains(system[$0]!) }, run: convert),
        Route(from: ["pdf"], to: ["png", "jpg"], run: renderPdf),
    ]

    static func damaged(_ job: Job) -> Friendly { Friendly("This file is damaged, or it isn't really \(job.from.uppercased()).") }

    // ImageIO looks at the content, not the name: a .jpg from the web is often WEBP.
    static func open(_ url: URL) -> CGImageSource? {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(s) > 0, properties(s, 0)[kCGImagePropertyPixelWidth] != nil else { return nil }
        return s
    }

    private static func properties(_ s: CGImageSource, _ i: Int) -> [CFString: Any] { CGImageSourceCopyPropertiesAtIndex(s, i, nil) as? [CFString: Any] ?? [:] }

    private static func convert(_ job: Job) throws {
        if job.from == "svg" { try write(job, [drawing(job)], [:], lossy: false); return }
        var source = open(job.inURL)
        if source == nil || CGImageSourceCreateImageAtIndex(source!, 0, nil) == nil {   // qoi, pcx and some dds
            try job.run(try Engine.ffmpeg.ensure(job), Media.input + [job.input, "-frames:v", "1", "read.png"])
            source = open(job.dir.appendingPathComponent("read.png"))
        }
        guard let source else { throw damaged(job) }
        let type = CGImageSourceGetType(source) as String? ?? "", count = CGImageSourceGetCount(source)

        if count > 1 && ["gif", "webp"].contains(job.to) && ["com.compuserve.gif", "org.webmproject.webp"].contains(type) {
            let frames = try (0..<count).map { i in (try render(job, source, i, deep: false, flat: false), delay(source, i)) }
            if job.to == "gif" { try writeGif(job, frames) } else { try writeWebp(job, frames, quality: 90) }
            return
        }
        // Icons hold the same picture in several sizes, so take the largest.
        let size = { (i: Int) in properties(source, i)[kCGImagePropertyPixelWidth] as? Int ?? 0 }
        let first = type == "com.microsoft.ico" ? (0..<count).max { size($0) < size($1) }! : CGImageSourceGetPrimaryImageIndex(source)
        let pages = type == "public.tiff" && job.to == "pdf" ? Array(0..<count) : [first]
        let flat = ["jpg", "bmp", "pdf"].contains(job.to), deep = ["png", "tif", "jxl"].contains(job.to)
        let lossy = ["public.jpeg", "org.webmproject.webp", "public.heic", "public.avif"].contains(type) || raw.contains(job.from)
        try write(job, try pages.map { try render(job, source, $0, deep: deep, flat: flat) }, properties(source, first), lossy: lossy, scan: type == "public.tiff")
    }

    /// The picture upright and in plain sRGB, which looks right in every program.
    private static func render(_ job: Job, _ source: CGImageSource, _ index: Int, deep: Bool, flat: Bool) throws -> CGImage {
        try job.check()
        guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { throw damaged(job) }
        let turn = properties(source, index)[kCGImagePropertyOrientation] as? Int ?? 1
        return try redraw(image, turn, deep: deep && image.bitsPerComponent > 8, flat: flat)
    }

    private static func redraw(_ image: CGImage, _ turn: Int, deep: Bool, flat: Bool) throws -> CGImage {
        let w = CGFloat(image.width), h = CGFloat(image.height), sideways = turn > 4
        let solid = flat || [.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo)
        let c = try canvas(sideways ? image.height : image.width, sideways ? image.width : image.height, deep: deep, solid: solid)
        let turns: [CGAffineTransform] = [.identity, .init(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0), .init(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h), .init(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h),
            .init(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w), .init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w), .init(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0), .init(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)]
        c.concatenate(turns[(1...8).contains(turn) ? turn - 1 : 0])
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()!
    }

    private static func canvas(_ w: Int, _ h: Int, deep: Bool = false, solid: Bool) throws -> CGContext {
        let info = (solid ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue | (deep ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        guard w > 0, h > 0, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: deep ? 16 : 8, bytesPerRow: 0, space: sRGB, bitmapInfo: info) else {
            throw Friendly("This picture is too large for the memory of this Mac.")
        }
        c.interpolationQuality = .high
        if solid { c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: w, height: h)) }
        return c
    }

    // Drawings have no pixel size of their own, so small ones are drawn large enough to be useful.
    private static func drawing(_ job: Job) throws -> CGImage {
        guard let picture = NSImage(contentsOf: job.inURL), picture.isValid, picture.size.width > 0, picture.size.height > 0 else { throw damaged(job) }
        let scale = min(max(1, 2048 / max(picture.size.width, picture.size.height)), 16384 / max(picture.size.width, picture.size.height))
        let w = max(1, (picture.size.width * scale).rounded()), h = max(1, (picture.size.height * scale).rounded())
        let c = try canvas(Int(w), Int(h), solid: ["jpg", "bmp", "pdf"].contains(job.to))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        picture.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return c.makeImage()!
    }

    private static func write(_ job: Job, _ images: [CGImage], _ source: [CFString: Any], lossy: Bool, scan: Bool = false) throws {
        let image = images[0], size = max(image.width, image.height)
        try job.check()
        switch job.to {
        case "webp":
            if size > 16383 { throw Friendly("This picture is too large for WEBP, which stops at 16383 pixels. Try PNG or JPG.") }
            try writeWebp(job, [(image, 0)], quality: 90)
        case "ico": try writeIcon(job, image)
        case "pdf":
            guard let pdf = CGContext(job.outURL as CFURL, mediaBox: nil, nil) else { throw Friendly("There isn't enough free space on the drive.") }
            // Scans know their paper size. Anything else is made to fit a normal page.
            let dpi = scan ? source[kCGImagePropertyDPIWidth] as? Double ?? 0 : 0
            for p in images {
                var picture = p
                if lossy, let jpeg = encode(p, "public.jpeg", quality: 0.92), let small = CGImage(jpegDataProviderSource: CGDataProvider(data: jpeg as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent) { picture = small }
                let scale = 72 / (dpi >= 50 ? dpi : max(96, Double(max(p.width, p.height)) / 11))
                var page = CGRect(x: 0, y: 0, width: Double(p.width) * scale, height: Double(p.height) * scale)
                pdf.beginPage(mediaBox: &page)
                pdf.draw(picture, in: page)
                pdf.endPage()
            }
            pdf.closePDF()
        default:
            // The date, place and camera stay. The picture is upright already, so the note that says how to turn it must go.
            var keep: [CFString: Any] = [kCGImagePropertyOrientation: 1, kCGImageDestinationLossyCompressionQuality: job.to == "heic" || job.to == "avif" ? 0.8 : 0.92]
            for k in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] { keep[k] = source[k] }
            var tiff = source[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            tiff[kCGImagePropertyTIFFOrientation] = 1
            tiff[kCGImagePropertyTIFFCompression] = job.to == "tif" ? 5 : nil   // LZW
            keep[kCGImagePropertyTIFFDictionary] = tiff
            guard let data = encode(image, system[job.to]!, extra: keep) else { throw Friendly("macOS couldn't save this picture as \(job.to.uppercased()).") }
            try data.write(to: job.outURL)
        }
    }

    private static func encode(_ image: CGImage, _ type: String, quality: Double = 1, extra: [CFString: Any]? = nil) -> Data? {
        let data = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, image, (extra ?? [kCGImageDestinationLossyCompressionQuality: quality]) as CFDictionary)
        return CGImageDestinationFinalize(d) ? data as Data : nil
    }

    private static func writeIcon(_ job: Job, _ image: CGImage) throws {
        let all = [256, 128, 64, 48, 32, 16], size = max(image.width, image.height)
        let top = all.last { $0 >= min(256, size) }!
        var head = Data([0, 0, 1, 0]), body = Data()
        let sizes = all.filter { $0 <= top }
        func number(_ n: Int, _ bytes: Int) { for i in 0..<bytes { head.append(UInt8(n >> (8 * i) & 255)) } }
        number(sizes.count, 2)
        for s in sizes {
            let c = try canvas(s, s, solid: false), scale = Double(s) / Double(size)
            let w = max(1, Double(image.width) * scale), h = max(1, Double(image.height) * scale)
            c.draw(image, in: CGRect(x: (Double(s) - w) / 2, y: (Double(s) - h) / 2, width: w, height: h))
            let png = encode(c.makeImage()!, "public.png")!
            head += [UInt8(s & 255), UInt8(s & 255), 0, 0, 1, 0, 32, 0]
            number(png.count, 4)
            number(6 + 16 * sizes.count + body.count, 4)
            body += png
        }
        try (head + body).write(to: job.outURL)
    }

    private static func delay(_ s: CGImageSource, _ i: Int) -> Double {
        let p = properties(s, i)
        let gif = p[kCGImagePropertyGIFDictionary] as? [CFString: Any], webp = p[kCGImagePropertyWebPDictionary] as? [CFString: Any]
        let t = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? webp?[kCGImagePropertyWebPUnclampedDelayTime] as? Double ?? 0.1
        return t < 0.011 ? 0.1 : t   // like browsers
    }

    private static func writeGif(_ job: Job, _ frames: [(CGImage, Double)]) throws {
        guard let d = CGImageDestinationCreateWithURL(job.outURL as CFURL, system["gif"]! as CFString, frames.count, nil) else { throw damaged(job) }
        CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (image, delay) in frames { CGImageDestinationAddImage(d, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary) }
        if !CGImageDestinationFinalize(d) { throw damaged(job) }
    }

    private static func writeWebp(_ job: Job, _ frames: [(CGImage, Double)], quality: Int) throws {
        let ffmpeg = try Engine.ffmpeg.ensure(job)
        var list = "ffconcat version 1.0\n"
        for (i, f) in frames.enumerated() {
            try encode(f.0, "public.png")!.write(to: job.dir.appendingPathComponent("f\(i).png"))
            list += "file f\(i).png\nduration \(f.1)\n"
        }
        try Data(list.utf8).write(to: job.dir.appendingPathComponent("frames.txt"))
        let from = frames.count > 1 ? ["-f", "concat", "-i", "frames.txt", "-fps_mode", "vfr", "-c:v", "libwebp_anim", "-loop", "0"] : ["-i", "f0.png", "-c:v", "libwebp"]
        try job.run(ffmpeg, ["-v", "error", "-nostdin", "-y"] + from + ["-quality", String(quality), "out.webp"])
    }

    // ---------------------------------------------------------------- Compress

    /// False if it isn't a format that can be made smaller. Pixel size (up to limit), colour profile, orientation and photo details stay as they are.
    static func shrink(_ job: Job, _ input: URL, _ output: URL, limit: Int? = nil) throws -> Bool {
        guard let source = open(input), let type = CGImageSourceGetType(source) as String? else { return false }
        let count = CGImageSourceGetCount(source)
        switch type {
        case "public.jpeg", "public.tiff":
            guard let d = CGImageDestinationCreateWithURL(output as CFURL, type as CFString, type == "public.tiff" ? count : 1, nil) else { return false }
            var how: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.6]
            if let limit, let p = Optional(properties(source, 0)), max(p[kCGImagePropertyPixelWidth] as? Int ?? 0, p[kCGImagePropertyPixelHeight] as? Int ?? 0) > limit { how[kCGImageDestinationImageMaxPixelSize] = limit }
            if type == "public.tiff" {
                for i in 0..<count {   // without loss
                    var tiff = properties(source, i)[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
                    tiff[kCGImagePropertyTIFFCompression] = 5
                    CGImageDestinationAddImageFromSource(d, source, i, [kCGImagePropertyTIFFDictionary: tiff] as CFDictionary)
                }
            } else { CGImageDestinationAddImageFromSource(d, source, 0, how as CFDictionary) }
            return CGImageDestinationFinalize(d)
        case "org.webmproject.webp":
            try writeWebp(job, (0..<count).map { (try render(job, source, $0, deep: false, flat: false), delay(source, $0)) }, quality: 75)
            if output.lastPathComponent != "out.webp" { try FileManager.default.moveItem(at: job.dir.appendingPathComponent("out.webp"), to: output) }
            return true
        case "com.compuserve.gif":
            try job.run(try Engine.ffmpeg.ensure(job), ["-v", "error", "-nostdin", "-y", "-i", input.lastPathComponent, "-filter_complex",
                "[0:v]split[a][b];[a]palettegen=max_colors=128[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle", "-fps_mode", "passthrough", output.lastPathComponent])
            return true
        case "public.png": try shrinkPng(job, input, output, limit); return true
        default: return false
        }
    }

    private static func shrinkPng(_ job: Job, _ input: URL, _ output: URL, _ limit: Int?) throws {
        let ffmpeg = try Engine.ffmpeg.ensure(job)
        let original = try chunks(input)
        if original.contains(where: { $0.name == "acTL" }) { throw Friendly("This is an animated PNG, which FileEasy can't compress.") }
        let fit = limit.map { "scale='min(iw,\($0))':'min(ih,\($0))':force_original_aspect_ratio=decrease:flags=lanczos" } ?? "null"
        let command = { (extra: [String]) in ["-v", "info", "-nostdin", "-hide_banner", "-y", "-i", input.lastPathComponent] + extra }
        func finish() throws {
            // FFmpeg only passes on the pixels. The colour profile, resolution and notes are put back.
            let keep = Set(["iCCP", "sRGB", "gAMA", "cHRM", "cICP", "pHYs", "eXIf", "tEXt", "zTXt", "iTXt"])
            let made = try chunks(output).filter { !keep.contains($0.name) }
            var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + made[0].bytes
            for c in original where keep.contains(c.name) { png += c.bytes }
            for c in made.dropFirst() { png += c.bytes }
            try png.write(to: output)
        }
        // 256 colours are a third of the size and look the same, except in soft transparency and some fine gradients.
        if try opaque(input) {
            try job.run(ffmpeg, command(["-filter_complex", "[0:v]\(fit),format=rgb24,split[a][b];[a]palettegen=max_colors=256:reserve_transparent=0[p];[b][p]paletteuse=dither=sierra2_4a",
                                         "-pred", "none", "-compression_level", "9", output.lastPathComponent]))
            var likeness = 0.0
            try job.run(ffmpeg, command(["-i", output.lastPathComponent, "-filter_complex", "[0:v]\(fit),format=gbrp[a];[1:v]format=gbrp[b];[a][b]psnr", "-f", "null", "-"])) { line in
                if let m = line.match(#"PSNR.* average:(inf|[\d.]+)"#) { likeness = Double(m[1]) ?? 99 }
            }
            if likeness >= 32 { try finish(); return }
        }
        try job.run(ffmpeg, command(["-vf", fit, "-pred", "mixed", "-compression_level", "9", output.lastPathComponent]))
        try finish()
    }

    private static func opaque(_ url: URL) throws -> Bool {
        guard let s = open(url), let image = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return false }
        if [.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo) { return true }
        let c = try canvas(image.width, image.height, solid: false)
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let p = c.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<image.height { for x in 0..<image.width where p[y * c.bytesPerRow + x * 4 + 3] != 255 { return false } }
        return true
    }

    private static func chunks(_ url: URL) throws -> [(name: String, bytes: Data)] {
        let d = [UInt8](try Data(contentsOf: url))
        var all: [(String, Data)] = [], i = 8
        while i + 12 <= d.count {
            let n = d[i..<i + 4].reduce(0) { $0 << 8 | Int($1) }
            guard i + 12 + n <= d.count else { break }
            all.append((String(decoding: d[i + 4..<i + 8], as: UTF8.self), Data(d[i..<i + 12 + n])))
            i += 12 + n
        }
        if all.first?.0 != "IHDR" { throw Friendly("This picture is damaged.") }
        return all
    }

    // ---------------------------------------------------------------- PDF

    static func openPdf(_ job: Job) throws -> PDFDocument {
        guard let pdf = PDFDocument(url: job.inURL) else { throw damaged(job) }
        if pdf.isLocked { throw Friendly("This PDF is protected with a password. Save a copy without the password and try again.") }
        if pdf.pageCount == 0 { throw Friendly("This PDF has no pages.") }
        return pdf
    }

    /// Pages to pictures at 200 dpi.
    private static func renderPdf(_ job: Job) throws {
        let pdf = try openPdf(job), count = pdf.pageCount
        for i in 0..<count {
            try job.check()
            try autoreleasepool {
                guard let page = pdf.page(at: i) else { throw damaged(job) }
                let box = page.bounds(for: .cropBox), sideways = page.rotation % 180 != 0
                let size = sideways ? CGSize(width: box.height, height: box.width) : box.size
                let scale = min(200 / 72.0, 10000 / max(size.width, size.height))   // posters are capped to keep memory use sane
                let c = try canvas(max(1, Int((size.width * scale).rounded())), max(1, Int((size.height * scale).rounded())), solid: true)
                c.scaleBy(x: scale, y: scale)
                page.draw(with: .cropBox, to: c)
                let name = "page-" + String(repeating: "0", count: String(count).count - String(i + 1).count) + "\(i + 1).\(job.to)"
                try encode(c.makeImage()!, system[job.to]!, quality: 0.92)!.write(to: count == 1 ? job.outURL : try job.outDir().appendingPathComponent(name))
            }
            job.onProgress(Double(i + 1) / Double(count))
        }
    }
}

/// The "Compress" entry: a smaller copy in the same format. Video and audio are in Media.swift.
enum Compressor {
    static let routes = [
        Route(from: ["jpg", "jpeg", "jfif", "png", "webp", "gif", "tif", "tiff"], to: [Formats.compress]) { job in
            if try !Images.shrink(job, job.inURL, job.outURL) { throw Images.damaged(job) }
        },
        Route(from: ["pdf"], to: [Formats.compress], run: pdf),
        Route(from: ["docx", "docm", "pptx", "pptm", "ppsx", "xlsx", "xlsm"], to: [Formats.compress], run: office),
    ]

    static let alreadySmall = Friendly("It is already well compressed, so no copy was made.")
    private static let signed = Friendly("This file is digitally signed. Compressing it would break the signature.")

    private static func pdf(_ job: Job) throws {
        try Documents.checkFile(job)
        if try Data(contentsOf: job.inURL, options: .mappedIfSafe).range(of: Data("/ByteRange".utf8)) != nil { throw signed }
        let before = try Images.openPdf(job), size = Job.size(job.inURL)
        // Pictures go to 200 dpi, text stays text. How well each way works differs between versions of macOS, so there are two.
        let pictures: [String: Any] = ["Compression Quality": 0.4, "ImageCompression": "ImageJPEGCompress", "ImageScaleSettings": ["ImageResolution": 200, "ImageScaleFactor": 0, "ImageScaleInterpolate": 3]]
        let filter = job.dir.appendingPathComponent("smaller.qfilter")
        try PropertyListSerialization.data(fromPropertyList: ["Name": "FileEasy", "FilterType": 1, "Domains": ["Applications": true], "FilterData": ["ColorSettings": ["ImageSettings": pictures]]] as [String: Any], format: .xml, options: 0).write(to: filter)
        var ways: [[PDFDocumentWriteOption: Any]] = [[.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true]]
        if let quartz = QuartzFilter(url: filter) { ways.insert([PDFDocumentWriteOption(rawValue: "QuartzFilter"): quartz], at: 0) }
        var tried = "\(size) bytes", safe = false
        for how in ways {
            try job.check()
            try? FileManager.default.removeItem(at: job.outURL)
            guard before.write(to: job.outURL, withOptions: how), let after = PDFDocument(url: job.outURL) else { tried += ", failed"; continue }
            tried += ", \(Job.size(job.outURL))"
            if contents(after) != contents(before) { tried += " but incomplete"; continue }
            safe = true
            if Double(Job.size(job.outURL)) <= Double(size) * 0.95 { return }
        }
        throw Friendly(safe ? alreadySmall.message : "This PDF can't be compressed safely.", tried)
    }

    // What must be the same before and after: pages, letters, links and form fields, bookmarks.
    private static func contents(_ pdf: PDFDocument) -> [Int] {
        [pdf.pageCount, pdf.string?.count ?? 0, (0..<pdf.pageCount).reduce(0) { $0 + (pdf.page(at: $1)?.annotations.count ?? 0) }, pdf.outlineRoot?.numberOfChildren ?? 0]
    }

    // Office files are zip archives. Pictures are nearly always what makes them big, so only those are replaced.
    private static func office(_ job: Job) throws {
        try Documents.checkFile(job)
        let fm = FileManager.default
        let names = try job.run("/usr/bin/unzip", ["-Z1", job.input]).split(separator: "\n").map(String.init)
        if names.contains(where: { $0.lowercased().hasPrefix("_xmlsignatures/") }) { throw signed }
        let pictures = names.filter { $0.match(#"^[\w/-]+/media/[\w .-]+\.(jpe?g|png)$"#, .caseInsensitive) != nil && !$0.contains("..") }
        if pictures.isEmpty { throw alreadySmall }
        try job.run("/usr/bin/unzip", ["-qq", "-o", job.input] + pictures + ["-d", "parts"])
        let parts = job.dir.appendingPathComponent("parts")
        var smaller: [String] = []
        for (i, name) in pictures.enumerated() {
            try job.check()
            let file = parts.appendingPathComponent(name)
            if Job.size(file) >= 50000 {
                let before = job.dir.appendingPathComponent("picture.\(i).\(file.pathExtension)"), after = job.dir.appendingPathComponent("small.\(i).\(file.pathExtension)")
                try fm.copyItem(at: file, to: before)
                // 2560 pixels fill a whole slide on a large screen. An odd picture stays as it is.
                if (try? Images.shrink(job, before, after, limit: 2560)) == true, (1..<Job.size(file)).contains(Job.size(after)) {
                    try fm.removeItem(at: file)
                    try fm.moveItem(at: after, to: file)
                    smaller.append(name)
                }
                try job.check()
            }
            job.onProgress(Double(i + 1) / Double(pictures.count))
        }
        if smaller.isEmpty { throw alreadySmall }
        try fm.copyItem(at: job.inURL, to: job.outURL)
        let zip = Job(parts, "zip")
        zip.dir = parts
        try zip.run("/usr/bin/zip", ["-q", "-X", "-9", "../" + job.output] + smaller)
    }
}
