import Foundation

/// zip, 7z, tar and friends, through the libarchive that comes with macOS.
enum Archives {
    private static let hasZstd: Bool = {   // it says "warning" if it would need a zstd program
        let a = archive_read_new()
        defer { archive_read_free(a) }
        return archive_read_support_filter_zstd(a) == 0
    }()

    static let routes = [
        Route(from: ["zip", "7z", "rar", "tar", "tgz", "tbz2", "txz", "bz2", "cab", "iso", "jar"] + (hasZstd ? ["zst"] : []), to: ["folder", "zip", "7z", "tar", "tar.gz", "tar.xz"], run: convert),
        Route(from: ["gz"], to: ["folder", "zip", "7z", "tar", "tar.xz"], run: convert),
        Route(from: ["xz"], to: ["folder", "zip", "7z", "tar", "tar.gz"], run: convert),
        Route(from: ["json"], to: ["csv", "xml", "yaml"], run: DataFiles.convert),
        Route(from: ["csv", "tsv"], to: ["csv", "tsv", "json", "xml"], run: DataFiles.convert),
        Route(from: ["xml"], to: ["json"], run: DataFiles.convert),
    ]

    private static let warn: Int32 = -20, end: Int32 = 1, rawFormat: Int32 = 0x90000

    private static func convert(_ job: Job) throws {
        let fm = FileManager.default, toFolder = job.to == "folder"
        let dir = toFolder ? try job.outDir() : job.dir.appendingPathComponent("files")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // Names without a declared encoding are UTF-8 (Mac, Linux) or the old DOS code page.
        if try !extract(job, dir, toFolder ? 1 : 0.3, "UTF-8") {
            try fm.removeItem(at: dir)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if try !extract(job, dir, toFolder ? 1 : 0.3, "CP437") { throw Friendly("This archive has file names that macOS can't read.") }
        }
        if try fm.contentsOfDirectory(atPath: dir.path).isEmpty { throw Friendly("This archive has no files in it.") }
        if toFolder { job.keepDownloadMark(try everything(dir).filter { $0.kind != S_IFDIR }.map { dir.appendingPathComponent($0.name) }) }
        else { try pack(job, dir); job.keepDownloadMark([job.outURL]) }
    }

    private struct Item { let name: String, kind: mode_t, mode: mode_t, size: Int64, time: Int }

    private static func everything(_ dir: URL) throws -> [Item] {
        try FileManager.default.subpathsOfDirectory(atPath: dir.path).sorted().map { name in
            var s = stat()
            if lstat(dir.path + "/" + name, &s) != 0 { throw Friendly("The files couldn't be read back.", String(cString: strerror(errno))) }
            return Item(name: name, kind: s.st_mode & S_IFMT, mode: s.st_mode & 0o755, size: s.st_size, time: s.st_mtimespec.tv_sec)
        }
    }

    // False if a file name isn't in the given encoding.
    private static func extract(_ job: Job, _ dir: URL, _ share: Double, _ charset: String) throws -> Bool {
        let a = archive_read_new()
        defer { archive_read_free(a) }
        // Named one by one: "all formats" includes mtree, which accepts almost any text file.
        _ = archive_read_support_filter_gzip(a)
        _ = archive_read_support_filter_bzip2(a)
        _ = archive_read_support_filter_xz(a)
        if hasZstd { _ = archive_read_support_filter_zstd(a) }
        _ = archive_read_support_format_tar(a)
        if ["gz", "bz2", "xz", "zst"].contains(job.from) { _ = archive_read_support_format_raw(a) }   // may be one compressed file, not a tar
        else {
            _ = archive_read_support_format_zip(a)
            _ = archive_read_support_format_7zip(a)
            _ = archive_read_support_format_rar(a)
            _ = archive_read_support_format_rar5(a)
            _ = archive_read_support_format_cab(a)
            _ = archive_read_support_format_iso9660(a)
        }
        _ = archive_read_set_options(a, "hdrcharset=" + charset)
        if archive_read_open_filename(a, job.inURL.path, 65536) < warn { throw bad(a, job) }

        let fm = FileManager.default
        var files: [String: URL] = [:], folders: [String: URL] = [:], links: [(name: String, target: String)] = []
        let size = max(1, Double(Job.size(job.inURL)))
        var buf = [UInt8](repeating: 0, count: 1 << 16)
        var e: OpaquePointer?
        while case let r = archive_read_next_header(a, &e), r != end {
            try job.check()
            if r != 0 && r != warn { throw bad(a, job) }
            if archive_entry_is_encrypted(e) != 0 { throw locked(nil) }
            let raw = archive_format(a) == rawFormat
            if raw && archive_filter_code(a, 0) == 0 { throw bad(a, job) }   // not compressed at all
            guard let stored = archive_entry_pathname_utf8(e) else { return false }
            let name = raw ? job.title : try clean(String(cString: stored))
            if name == "" || name == "__MACOSX" || name.hasPrefix("__MACOSX/") { continue }   // "./", and leftovers of Finder's zip files

            let kind = archive_entry_filetype(e)
            if kind == S_IFDIR { _ = try folder(&folders, dir, name); continue }
            if kind == S_IFLNK { links.append((name, archive_entry_symlink_utf8(e).map { String(cString: $0) } ?? "")); continue }
            if let hard = archive_entry_hardlink_utf8(e), archive_entry_size(e) == 0 {
                let target = try clean(String(cString: hard))
                if target != name, let from = files[target] { try copy(from, try place(&files, &folders, dir, name)) }
                continue
            }
            if kind != S_IFREG && archive_entry_hardlink_utf8(e) == nil { continue }   // devices, pipes

            let path = try place(&files, &folders, dir, name)
            guard fm.createFile(atPath: path.path, contents: nil), let f = FileHandle(forWritingAtPath: path.path) else { throw full() }
            defer { try? f.close() }
            while true {
                try job.check()
                let n = archive_read_data(a, &buf, buf.count)
                if n < 0 { throw bad(a, job) }
                if n == 0 { break }
                do { try f.write(contentsOf: buf[..<n]) } catch { throw full() }
                job.onProgress(min(1, Double(archive_filter_bytes(a, -1)) / size) * share)
            }
            fchmod(f.fileDescriptor, raw ? 0o644 : 0o600 | archive_entry_perm(e) & 0o755)   // programs must stay programs
            let time = archive_entry_mtime(e)
            if time > 0 && time < 4_000_000_000 { try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(time))], ofItemAtPath: path.path) }
        }
        // libarchive ignores gzip's checksum, so damaged data would come out looking fine.
        if archive_filter_code(a, 0) == 1 {
            do { try job.run("/usr/bin/gzip", ["-t", "-S", "." + job.from, job.input]) } catch let e as Friendly { throw damaged(job, e.details) }
        }
        // Apps and frameworks need their links. They are made last, so nothing is ever written through one, and only if they stay inside.
        for link in links where files[link.name] == nil && inside(link.name, link.target) {
            let path = try place(&files, &folders, dir, link.name)
            try? fm.createSymbolicLink(atPath: path.path, withDestinationPath: link.target)
        }
        if job.from == "iso", files.count == 1, let only = files.values.first, Job.size(only) < 4096, String(decoding: try Data(contentsOf: only), as: UTF8.self).contains("UDF") {
            throw Friendly("This disc image uses the UDF format, which FileEasy can't read. Double-click it to open it in Finder, then copy the files.")
        }
        return true
    }

    private static func copy(_ from: URL, _ to: URL) throws {
        try? FileManager.default.removeItem(at: to)
        try FileManager.default.copyItem(at: from, to: to)
    }

    // An archive name as a relative path that can't leave the output folder.
    private static func clean(_ name: String) throws -> String {
        let parts = name.split(separator: "/").map(String.init).filter { $0 != "." }
        if parts.contains("..") { throw Friendly("This archive tries to put files outside its own folder, so it was not opened. It may be malicious.") }
        return parts.joined(separator: "/").precomposedStringWithCanonicalMapping
    }

    // Where a file goes. Names that differ only in upper/lower case are different files elsewhere, so keep both.
    private static func place(_ files: inout [String: URL], _ folders: inout [String: URL], _ dir: URL, _ name: String) throws -> URL {
        if let known = files[name] { return known }   // same name again: the later one replaces it, like tar
        let path = name as NSString, leaf = path.lastPathComponent as NSString
        let home = path.deletingLastPathComponent == "" ? dir : try folder(&folders, dir, path.deletingLastPathComponent)
        var free = home.appendingPathComponent(leaf as String), i = 1
        while exists(free) {
            free = home.appendingPathComponent(leaf.deletingPathExtension + " (\(i))" + (leaf.pathExtension == "" ? "" : "." + leaf.pathExtension))
            i += 1
        }
        files[name] = free
        return free
    }

    // Where a folder goes, created if needed. It gets another name if there is a file in its place ("photos" and "Photos/b.txt").
    private static func folder(_ folders: inout [String: URL], _ dir: URL, _ name: String) throws -> URL {
        if let known = folders[name] { return known }
        var at = dir, key = ""
        for part in name.split(separator: "/") {
            key += (key == "" ? "" : "/") + part
            if folders[key] == nil {
                var path = at.appendingPathComponent(String(part)), i = 1, isDir: ObjCBool = false
                while FileManager.default.fileExists(atPath: path.path, isDirectory: &isDir), !isDir.boolValue || i > 1 { path = at.appendingPathComponent("\(part) (\(i))"); i += 1 }
                do { try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true) } catch { throw full() }
                folders[key] = path
            }
            at = folders[key]!
        }
        return at
    }

    private static func exists(_ url: URL) -> Bool { var s = stat(); return lstat(url.path, &s) == 0 }

    private static func inside(_ link: String, _ target: String) -> Bool {
        if target == "" || target.hasPrefix("/") { return false }
        var depth = link.split(separator: "/").count - 1
        for p in target.split(separator: "/") where p != "." {
            depth += p == ".." ? -1 : 1
            if depth < 0 { return false }
        }
        return true
    }

    private static func pack(_ job: Job, _ dir: URL) throws {
        let a = archive_write_new()
        defer { archive_write_free(a) }
        if archive_write_set_format_filter_by_ext(a, job.output) < 0 { throw full(a) }
        switch job.to {
        case "zip": _ = archive_write_set_options(a, "zip:hdrcharset=UTF-8")
        case "7z": _ = archive_write_set_options(a, "7zip:compression-level=3")   // same size, 3x faster than the default
        case "tar.xz": _ = archive_write_set_options(a, "xz:threads=0")
        default: break
        }
        if archive_write_open_filename(a, job.outURL.path) < 0 { throw full(a) }
        let items = try everything(dir)
        let total = max(1, Double(items.reduce(0) { $0 + ($1.kind == S_IFREG ? $1.size : 0) }))
        var sent = 0.0
        for item in items {
            try job.check()
            let path = dir.appendingPathComponent(item.name)
            let e = archive_entry_new()
            defer { archive_entry_free(e) }
            // Macs split "ü" into two characters, which looks wrong on Windows. The _utf8 version of this function would split it again.
            archive_entry_set_pathname(e, item.name.precomposedStringWithCanonicalMapping)
            archive_entry_set_filetype(e, UInt32(item.kind))
            archive_entry_set_perm(e, item.mode | 0o444)
            archive_entry_set_mtime(e, item.time, 0)
            if item.kind == S_IFLNK { archive_entry_set_symlink(e, try FileManager.default.destinationOfSymbolicLink(atPath: path.path)) }
            archive_entry_set_size(e, item.kind == S_IFREG ? item.size : 0)
            if archive_write_header(a, e) < warn { throw full(a) }
            guard item.kind == S_IFREG else { continue }
            let f = try FileHandle(forReadingFrom: path)
            defer { try? f.close() }
            while let d = try f.read(upToCount: 1 << 18), !d.isEmpty {
                try job.check()
                if d.withUnsafeBytes({ archive_write_data(a, $0.baseAddress, $0.count) }) != d.count { throw full(a) }
                sent += Double(d.count)
                job.onProgress(0.3 + 0.7 * sent / total)
            }
        }
        if archive_write_close(a) < 0 { throw full(a) }
    }

    private static func why(_ a: OpaquePointer?) -> String? { archive_error_string(a).map { String(cString: $0) } }

    private static func bad(_ a: OpaquePointer?, _ job: Job) -> Friendly {
        // Asking about encryption before a format was recognised crashes the library.
        if archive_format(a) != 0 && archive_read_has_encrypted_entries(a) > 0 || (why(a) ?? "").match("encrypt|passphrase|crypto", .caseInsensitive) != nil { return locked(why(a)) }
        return damaged(job, why(a))
    }

    private static func damaged(_ job: Job, _ why: String?) -> Friendly {
        Friendly("This file is damaged, isn't really a \(job.from.uppercased()) file, or uses a feature FileEasy can't read (such as an archive split into parts).", why)
    }
    private static func locked(_ why: String?) -> Friendly { Friendly("This archive is protected with a password, so FileEasy can't open it.", why) }
    private static func full(_ a: OpaquePointer? = nil) -> Friendly { Friendly("The files couldn't be written. The disk may be full.", a == nil ? nil : why(a)) }
}
