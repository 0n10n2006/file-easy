import Foundation
import CryptoKit

/// An error whose message is written for the person using the app.
struct Friendly: LocalizedError {
    let message: String
    var details: String? = nil
    init(_ message: String, _ details: String? = nil) { self.message = message; self.details = details }
    var errorDescription: String? { message }
}

struct Cancelled: Error {}

func describe(_ e: Error) -> String {
    let more = (e as? Friendly)?.details ?? ""
    return e.localizedDescription + (more.isEmpty ? "" : "\n" + more)
}

/// "Files of these types can become these types, and here is how."
struct Route {
    let from: [String]                    // lower-case extensions, no dot
    let to: [String]                      // target extensions in menu order ("folder" = extract)
    var available: () -> Bool = { true }  // unavailable routes are left out of the menu
    let run: (Job) throws -> Void         // reads job.input, writes job.output (or fills job.outDir)
}

enum Formats {
    static let compress = "compress"
    static let all = Media.routes + Documents.routes + Images.routes + Archives.routes + Compressor.routes

    private static let aliases = ["jpeg": "jpg", "jfif": "jpg", "tiff": "tif", "htm": "html", "yml": "yaml", "mpeg": "mpg", "markdown": "md",
                                  "tgz": "tar.gz", "tbz2": "tar.bz2", "txz": "tar.xz", "aif": "aiff", "heif": "heic"]
    private static let labels = ["folder": "Extract to folder", "docx": "Word (DOCX)", "xlsx": "Excel (XLSX)", "pptx": "PowerPoint (PPTX)", "txt": "Text (TXT)",
                                 "md": "Markdown (MD)", "odt": "OpenDocument (ODT)", "ods": "OpenDocument (ODS)", "odp": "OpenDocument (ODP)", "ico": "Icon (ICO)"]

    static func canon(_ ext: String) -> String { aliases[ext] ?? ext }
    static func label(_ to: String) -> String { labels[to] ?? to.uppercased() }
    private static func routes(_ ext: String) -> [Route] { all.filter { $0.from.contains(ext) && $0.available() } }
    static func sources() -> [String] { unique(all.flatMap { $0.from }) }

    static func targets(_ ext: String) -> [String] {
        unique(routes(ext).flatMap { $0.to }).filter { canon($0) != canon(ext) && $0 != compress }
    }

    static func find(_ ext: String, _ to: String) -> Route? {
        canon(ext) == canon(to) ? nil : routes(ext).first { $0.to.contains(to) }
    }

    private static func unique(_ a: [String]) -> [String] { var seen = Set<String>(); return a.filter { seen.insert($0).inserted } }
}

/// One file being converted. Converters only ever see safe names inside a private folder.
final class Job {
    let source: URL                       // the user's file. Never written to
    let from: String, to: String
    var dir = URL(fileURLWithPath: "/")   // private work folder, and the working directory of run()
    var input = "", output = ""           // safe names in dir: "in.mp4" is a copy of source, "out.mkv" is the result
    var inURL: URL { dir.appendingPathComponent(input) }
    var outURL: URL { dir.appendingPathComponent(output) }
    var title: String { source.deletingPathExtension().lastPathComponent }
    var folder: URL { source.deletingLastPathComponent() }
    var small: Bool { to == Formats.compress }
    var onProgress: (Double) -> Void = { _ in }    // 0..1, or negative for "unknown"
    var onStatus: (String?) -> Void = { _ in }

    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    init(_ source: URL, _ to: String) {
        self.source = source.standardizedFileURL
        from = source.pathExtension.lowercased()
        self.to = to.lowercased()
    }

    /// For several output files: fill this folder instead of output.
    func outDir() throws -> URL {
        let d = dir.appendingPathComponent("outdir")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if let p = process { Job.kill(p) }
    }

    func check() throws {
        lock.lock(); defer { lock.unlock() }
        if cancelled { throw Cancelled() }
    }

    /// Converts and returns the new file or folder.
    func execute() throws -> URL {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isDir) else { throw Friendly("The file no longer exists.") }
        if isDir.boolValue { throw Friendly("This is a folder. FileEasy works on files.") }
        let kind = from.isEmpty ? "files without an extension" : from.uppercased() + (small ? " files" : "")
        guard let route = Formats.find(from, to) else { throw Friendly(small ? "FileEasy can't compress \(kind)." : "Can't convert \(kind) to \(to.uppercased()).") }

        // On the same drive as the result, so finishing is an instant rename.
        do { dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: source, create: true) }
        catch { throw Friendly("FileEasy can't save files in this folder. Copy the file somewhere else and try again.", error.localizedDescription) }
        defer { try? fm.removeItem(at: dir) }
        input = "in." + from
        output = "out." + (small ? from : to)
        do { try fm.copyItem(at: source.resolvingSymlinksInPath(), to: inURL) }   // instant on APFS: a clone
        catch { throw Friendly("macOS wouldn't let FileEasy read this file. Check System Settings > Privacy & Security > Files and Folders.", error.localizedDescription) }
        chflags(inURL.path, 0)
        chmod(inURL.path, 0o600)

        onProgress(-1)
        try route.run(self)
        try check()

        var name = title
        if name.lowercased().hasSuffix(".tar") { name = String(name.dropLast(4)) }
        let made = dir.appendingPathComponent("outdir")
        if fm.fileExists(atPath: made.path) {
            let items = try fm.contentsOfDirectory(at: made, includingPropertiesForKeys: [.isRegularFileKey])
            if items.isEmpty { throw Friendly("Nothing came out of the conversion.") }
            // notes.txt.gz holds just notes.txt: no need for a folder around it.
            if items.count == 1, items[0].lastPathComponent == title, try items[0].resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                return try place(items[0], (title as NSString).deletingPathExtension, (title as NSString).pathExtension)
            }
            return try place(made, name, "")
        }
        let size = Job.size(outURL)
        if size == 0 { throw Friendly("The conversion didn't produce a file.") }
        guard small else { return try place(outURL, name, to) }
        if Double(size) > Double(Job.size(inURL)) * 0.95 { throw Compressor.alreadySmall }
        keepDownloadMark([outURL])
        let ext = outURL.pathExtension
        return try place(outURL, name + " (compressed)", ext == from ? source.pathExtension : ext)
    }

    static func size(_ url: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0 }

    // Never overwrites: the move itself fails if the name is taken, so there is no check-then-write gap.
    private func place(_ item: URL, _ name: String, _ ext: String) throws -> URL {
        for i in 0... {
            // URLs split "ü" into two characters. The name on disk should be the usual, single one, also for Windows' sake.
            let leaf = (name + (i == 0 ? "" : " (\(i))") + (ext.isEmpty ? "" : "." + ext)).precomposedStringWithCanonicalMapping
            let target = folder.appendingPathComponent(leaf)
            if renamex_np(item.path, folder.path + "/" + leaf, UInt32(RENAME_EXCL)) == 0 { return target }
            let code = errno
            if code == EEXIST || code == ENOTEMPTY || FileManager.default.fileExists(atPath: target.path) { continue }
            do { try FileManager.default.moveItem(at: item, to: target); return target }   // network and FAT drives can't do the above
            catch { throw Friendly("macOS wouldn't let FileEasy save in this folder. Check System Settings > Privacy & Security > Files and Folders.", error.localizedDescription) }
        }
        fatalError()
    }

    // Files that came from the internet keep that mark, so Gatekeeper still checks what was inside.
    func keepDownloadMark(_ files: [URL]) {
        let name = "com.apple.quarantine"
        var mark = [UInt8](repeating: 0, count: 1024)
        let n = getxattr(inURL.path, name, &mark, mark.count, 0, 0)
        if n > 0 { for f in files { setxattr(f.path, name, mark, n, 0, XATTR_NOFOLLOW) } }
    }

    /// Runs a program in the job folder. Throws on failure. Returns its output.
    @discardableResult
    func run(_ exe: String, _ args: [String], timeout: Double = 0, allowFailure: Bool = false, onErrorLine: ((String) -> Void)? = nil) throws -> String {
        try check()
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.currentDirectoryURL = dir
        p.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "en_US.UTF-8"]) { $1 }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        try p.run()
        lock.lock(); process = p; let late = cancelled; lock.unlock()
        if late { Job.kill(p) }
        defer { lock.lock(); process = nil; lock.unlock() }

        var timedOut = false
        let timer = DispatchWorkItem { timedOut = true; Job.kill(p) }
        if timeout > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer) }
        var stdout = Data()
        let reading = DispatchGroup()
        DispatchQueue.global().async(group: reading) { stdout = out.fileHandleForReading.readDataToEndOfFile() }
        var tail: [String] = [], rest = Data()
        let line = { (d: Data) in
            let s = String(decoding: d, as: UTF8.self)
            if s.isEmpty { return }
            tail.append(s)
            if tail.count > 25 { tail.removeFirst() }
            onErrorLine?(s)
        }
        while case let d = err.fileHandleForReading.availableData, !d.isEmpty {
            rest.append(d)
            while let end = rest.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                line(Data(rest[..<end]))
                rest = Data(rest[(end + 1)...])
            }
        }
        line(rest)
        reading.wait()
        p.waitUntilExit()
        timer.cancel()
        try check()
        if timedOut { throw Friendly("The conversion took too long and was stopped.") }
        if p.terminationStatus != 0 && !allowFailure {
            throw Friendly("The file couldn't be \(small ? "compressed" : "converted"). It may be damaged or in an unusual format.", tail.joined(separator: "\n"))
        }
        return String(decoding: stdout, as: UTF8.self)
    }

    private static func kill(_ p: Process) {
        guard p.isRunning else { return }
        p.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { Darwin.kill(p.processIdentifier, SIGKILL) } }
    }
}

/// A converter program, downloaded once from its official release page and checked against a known hash.
struct Engine {
    let name: String, label: String, sizeMB: Int, exe: String, member: String, strip: Int, url: String, sha256: String

    #if arch(arm64)
    static let ffmpeg = Engine(name: "ffmpeg-7.1.4-1", label: "video and audio converter", sizeMB: 31, exe: "ffmpeg", member: "ffmpeg", strip: 0,
        url: "https://github.com/jellyfin/jellyfin-ffmpeg/releases/download/v7.1.4-1/jellyfin-ffmpeg_7.1.4-1_portable_macarm64-gpl.tar.xz",
        sha256: "2df8d70e71622ee8adbaf702a5c2158c24ecee0a9a689b096f5e7f9932aa5e3f")
    static let pandoc = Engine(name: "pandoc-3.15", label: "document converter", sizeMB: 47, exe: "pandoc", member: "pandoc-3.15-arm64/bin/pandoc", strip: 2,
        url: "https://github.com/jgm/pandoc/releases/download/3.15/pandoc-3.15-arm64-macOS.zip",
        sha256: "71b87dae3a842e217588afcc2a263562eed7e97c262b15793721d7a687f17903")
    #else
    static let ffmpeg = Engine(name: "ffmpeg-7.1.4-1", label: "video and audio converter", sizeMB: 37, exe: "ffmpeg", member: "ffmpeg", strip: 0,
        url: "https://github.com/jellyfin/jellyfin-ffmpeg/releases/download/v7.1.4-1/jellyfin-ffmpeg_7.1.4-1_portable_mac64-gpl.tar.xz",
        sha256: "ce194315cd403c7866225ac54f350e75ffaf30bef4981a4382f747cdd3f5c28e")
    static let pandoc = Engine(name: "pandoc-3.15", label: "document converter", sizeMB: 31, exe: "pandoc", member: "pandoc-3.15-x86_64/bin/pandoc", strip: 2,
        url: "https://github.com/jgm/pandoc/releases/download/3.15/pandoc-3.15-x86_64-macOS.zip",
        sha256: "90e0c66d00fb4dd2333c11d26498f57093548a68e58a1d0f5ffe874dd8624ca8")
    #endif
    static let all = [ffmpeg, pandoc]

    static var home: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FileEasy") }

    /// Full path of the program, downloading it first if needed.
    func ensure(_ job: Job) throws -> String {
        let fm = FileManager.default, root = Engine.home.appendingPathComponent("engines")
        let dir = root.appendingPathComponent(name), program = dir.appendingPathComponent(exe).path
        if fm.fileExists(atPath: program) { return program }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let gate = open(root.appendingPathComponent(name + ".lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        defer { close(gate) }   // also unlocks
        while flock(gate, LOCK_EX | LOCK_NB) != 0 { try job.check(); usleep(250_000) }
        if fm.fileExists(atPath: program) { return program }

        let tmp = root.appendingPathComponent(name + ".tmp")
        try? fm.removeItem(at: tmp)
        try fm.createDirectory(at: tmp.appendingPathComponent("x"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        job.onStatus("Getting the \(label) (\(sizeMB) MB, one time only)")
        let archive = tmp.appendingPathComponent("download")
        do { try Download(job).fetch(URL(string: url)!, to: archive) }
        catch let e as URLError { throw Friendly("Couldn't download the \(label). Check your internet connection and try again.", e.localizedDescription) }
        let actual = SHA256.hash(data: try Data(contentsOf: archive, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        if actual != sha256 { throw Friendly("The \(label) download failed its safety check, so it was thrown away. Try again.", "SHA-256 " + actual) }
        let unpack = Job(archive, "folder")
        unpack.dir = tmp
        do { try unpack.run("/usr/bin/tar", ["-xf", "download", "-C", "x", "--strip-components", String(strip), member]) }
        catch let e as Friendly { throw Friendly("The \(label) couldn't be unpacked. Check that the drive has free space.", e.details) }
        try? fm.removeItem(at: dir)
        try fm.moveItem(at: tmp.appendingPathComponent("x"), to: dir)
        job.onProgress(-1)
        job.onStatus(nil)
        return program
    }
}

private final class Download: NSObject, URLSessionDownloadDelegate {
    let job: Job, done = DispatchSemaphore(value: 0)
    var target: URL!, error: Error?
    init(_ job: Job) { self.job = job }

    func fetch(_ url: URL, to target: URL) throws {
        self.target = target
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent": "FileEasy"]
        config.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.downloadTask(with: url).resume()
        while done.wait(timeout: .now() + 0.25) == .timedOut { try job.check() }
        if let error { throw error }
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData: Int64, totalBytesWritten n: Int64, totalBytesExpectedToWrite all: Int64) {
        if all > 0 { job.onProgress(Double(n) / Double(all)) }
    }

    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if (t.response as? HTTPURLResponse)?.statusCode != 200 { error = URLError(.badServerResponse); return }
        do { try FileManager.default.moveItem(at: location, to: target) } catch { self.error = error }
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        if let e { error = e }
        done.signal()
    }
}

extension String {
    /// The groups of the first match ("" for a group that took no part), or nil.
    func match(_ pattern: String, _ options: NSRegularExpression.Options = []) -> [String]? {
        let s = self as NSString
        guard let m = try! NSRegularExpression(pattern: pattern, options: options).firstMatch(in: self, range: NSRange(location: 0, length: s.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : s.substring(with: m.range(at: $0)) }
    }
    func has(_ pattern: String) -> Bool { match(pattern) != nil }

    func replacing(_ pattern: String, _ template: String) -> String {
        replacingOccurrences(of: pattern, with: template, options: [.regularExpression, .caseInsensitive])
    }

    var html: String {
        replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// Reads text whatever its encoding: byte order mark, then UTF-8, then what the page says, then Windows Western.
func readText(_ url: URL) throws -> String {
    let d = try Data(contentsOf: url)
    var text: String?
    if d.starts(with: [0xFF, 0xFE]) { text = String(data: d.dropFirst(2), encoding: .utf16LittleEndian) }
    else if d.starts(with: [0xFE, 0xFF]) { text = String(data: d.dropFirst(2), encoding: .utf16BigEndian) }
    else { text = String(data: d.starts(with: [0xEF, 0xBB, 0xBF]) ? d.dropFirst(3) : d, encoding: .utf8) }
    if text == nil, let name = String(decoding: d.prefix(2048), as: UTF8.self).match("<meta[^>]+charset\\s*=\\s*[\"']?([\\w-]+)", .caseInsensitive)?[1], !name.lowercased().hasPrefix("utf") {
        let known = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        if known != kCFStringEncodingInvalidId { text = String(data: d, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(known))) }
    }
    return (text ?? String(data: d, encoding: .windowsCP1252) ?? String(data: d, encoding: .isoLatin1)!).replacingOccurrences(of: "\0", with: "")
}
