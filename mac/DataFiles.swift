import Foundation

/// JSON, XML, CSV and TSV. Values stay the exact text they were (1.10, 007, 12345678901234567890).
/// The same rules as DataFiles in src/Archives.cs: keep the two in step.
enum DataFiles {
    private static let maxDepth = 200
    private static let deep = Friendly("This file is nested too deeply to convert.")

    private indirect enum Value {
        case object([(key: String, value: Value)]), array([Value]), string(String), literal(String)   // literal: number, true, false, null
        var children: Int {
            switch self {
            case .object(let o): return o.count
            case .array(let a): return a.count
            default: return 0
            }
        }
        var isObject: Bool { if case .object = self { return true }; return false }
    }

    static func convert(_ job: Job) throws {
        if job.from == "xml" { try save(job, json(try loadXml(job), 0) + "\n"); return }
        let text = try readText(job.inURL)
        if job.from == "json" {
            var reader = JsonReader(job: job, s: Array(text.utf8))
            let value = try reader.read()
            switch job.to {
            case "csv": try save(job, writeTable(try tabulate(value), ","))
            case "xml": try save(job, xml("root", value, "item"))
            default: try save(job, yaml(value, 0, false))
            }
            return
        }
        let table = try readTable(job, text)
        if table.isEmpty { throw Friendly("This file is empty.") }
        switch job.to {
        case "json": try save(job, json(records(table), 0) + "\n")
        case "xml": try save(job, xml("rows", records(table), "row"))
        default: try save(job, writeTable(table, job.to == "tsv" ? "\t" : ","))
        }
    }

    // Excel needs the byte order mark to see that a CSV is UTF-8; JSON and YAML readers don't want one.
    private static func save(_ job: Job, _ text: String) throws {
        try (Data(job.to == "csv" || job.to == "tsv" ? [0xEF, 0xBB, 0xBF] : []) + Data(text.utf8)).write(to: job.outURL)
    }

    // ---------------------------------------------------------------- JSON and YAML

    private struct JsonReader {
        let job: Job, s: [UInt8]
        var i = 0
        init(job: Job, s: [UInt8]) { self.job = job; self.s = s }

        mutating func read() throws -> Value {
            let v = try value(0)
            space()
            if i < s.count { throw bad() }
            return v
        }

        func bad() -> Friendly { Friendly("This isn't valid JSON. The problem is on line \(s.prefix(i).filter { $0 == 10 }.count + 1).") }
        mutating func space() { while i < s.count, [32, 9, 13, 10].contains(s[i]) { i += 1 } }
        mutating func next(_ c: Character) -> Bool { space(); if i < s.count, s[i] == c.asciiValue! { i += 1; return true }; return false }
        mutating func need(_ c: Character) throws { if !next(c) { throw bad() } }

        mutating func value(_ depth: Int) throws -> Value {
            try job.check()
            if depth > maxDepth { throw deep }
            if next("{") {
                var o: [(key: String, value: Value)] = [], seen: [String: Int] = [:]
                if next("}") { return .object(o) }
                repeat {
                    space()
                    let key = try string()
                    try need(":")
                    let v = try value(depth + 1)
                    if let at = seen[key] { o[at].value = v }   // repeated key: the last one counts, as in browsers
                    else { seen[key] = o.count; o.append((key, v)) }
                } while next(",")
                try need("}")
                return .object(o)
            }
            if next("[") {
                var list: [Value] = []
                if next("]") { return .array(list) }
                repeat { list.append(try value(depth + 1)) } while next(",")
                try need("]")
                return .array(list)
            }
            if i < s.count && s[i] == 34 { return .string(try string()) }
            let start = i
            while i < s.count, s[i] > 32, !",]}:[{\"".utf8.contains(s[i]) { i += 1 }
            let word = String(decoding: s[start..<i], as: UTF8.self)
            if !word.has(#"^(-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?|true|false|null)\z"#) { i = start; throw bad() }
            return .literal(word)
        }

        mutating func string() throws -> String {
            if i >= s.count || s[i] != 34 { throw bad() }
            var out: [UInt8] = [], units: [UInt16] = []
            func flushed() -> [UInt8] { Array(String(decoding: units, as: UTF16.self).utf8) }   // \u pairs belong together
            i += 1
            while i < s.count, s[i] >= 32 {
                let c = s[i]
                if c == 92 && i + 5 < s.count && s[i + 1] == 117 {
                    let hex = String(decoding: s[i + 2..<i + 6], as: UTF8.self)
                    guard hex.has("^[0-9A-Fa-f]{4}$"), let code = UInt16(hex, radix: 16) else { throw bad() }
                    units.append(code)
                    i += 6
                    continue
                }
                if !units.isEmpty { out += flushed(); units = [] }
                if c == 34 { i += 1; return String(decoding: out, as: UTF8.self) }
                if c != 92 { out.append(c); i += 1; continue }
                i += 1
                guard i < s.count, let k = Array("\"\\/bfnrt".utf8).firstIndex(of: s[i]) else { throw bad() }
                out.append([34, 92, 47, 8, 12, 10, 13, 9][k])
                i += 1
            }
            throw bad()
        }
    }

    // indent < 0 writes everything on one line.
    private static func json(_ v: Value, _ indent: Int) -> String {
        var parts: [String], open = "{", close = "}"
        let inner = indent < 0 ? -1 : indent + 2
        switch v {
        case .object(let o): parts = o.map { quoted($0.key) + (indent < 0 ? ":" : ": ") + json($0.value, inner) }
        case .array(let a): parts = a.map { json($0, inner) }; open = "["; close = "]"
        case .string(let s): return quoted(s)
        case .literal(let l): return l
        }
        if parts.isEmpty { return open + close }
        if indent < 0 { return open + parts.joined(separator: ",") + close }
        let pad = "\n" + String(repeating: " ", count: inner)
        return open + pad + parts.joined(separator: "," + pad) + "\n" + String(repeating: " ", count: indent) + close
    }

    private static func quoted(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 32 || (127...159).contains(u.value) || [0x2028, 0x2029, 0xFEFF, 0xFFFE, 0xFFFF].contains(u.value) { out += String(format: "\\u%04x", u.value) }
                else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }

    // Anything YAML could take for a number, date, yes/no or syntax is quoted.
    private static func plain(_ s: String) -> Bool { s.match(#"^(?!(true|false|null|yes|no|on|off|y|n)\z)[A-Za-z][A-Za-z0-9_-]*\z"#, .caseInsensitive) != nil }

    private static func yaml(_ v: Value, _ indent: Int, _ inList: Bool) -> String {
        if case .string(let s) = v, plain(s) { return s + "\n" }
        if v.children == 0 { return json(v, -1) + "\n" }
        var lines: [(String, Value, Bool)] = []
        if case .object(let o) = v { lines = o.map { ((plain($0.key) ? $0.key : quoted($0.key)) + ":" + ($0.value.children > 0 ? "\n" : " "), $0.value, false) } }
        if case .array(let a) = v { lines = a.map { ("- ", $0, true) } }
        let pad = String(repeating: " ", count: indent)
        return lines.enumerated().map { i, l in (i > 0 || !inList ? pad : "") + l.0 + yaml(l.1, indent + 2, l.2) }.joined()
    }

    // ---------------------------------------------------------------- XML

    private static func loadXml(_ job: Job) throws -> Value {
        let data = try Data(contentsOf: job.inURL)
        if try readText(job.inURL).contains("<!DOCTYPE") { throw Friendly("This XML file has a DOCTYPE section, which FileEasy doesn't open for safety reasons.") }
        let doc: XMLDocument
        do { doc = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace, .nodePreserveCDATA]) }
        catch {
            let line = error.localizedDescription.match(#"[Ll]ine (\d+)"#)?[1]
            throw Friendly("This isn't valid XML." + (line.map { " The problem is on line \($0)." } ?? ""), error.localizedDescription)
        }
        guard let root = doc.rootElement() else { throw Friendly("This isn't valid XML.") }
        return .object([(decode(root.name ?? ""), try value(job, root, 0))])
    }

    // Attributes become "@name", text next to them "#text", repeated elements an array.
    private static func value(_ job: Job, _ e: XMLElement, _ depth: Int) throws -> Value {
        try job.check()
        if depth > maxDepth { throw deep }
        var o: [(key: String, value: Value)] = (e.namespaces ?? []).map { ("@xmlns" + ($0.name == nil || $0.name == "" ? "" : ":" + $0.name!), .string($0.stringValue ?? "")) }
        o += (e.attributes ?? []).map { ("@" + decode($0.name ?? ""), .string($0.stringValue ?? "")) }
        var groups: [String: (at: Int, all: [Value])] = [:], text = ""
        for n in e.children ?? [] {
            guard let child = n as? XMLElement else { if n.kind == .text { text += n.stringValue ?? "" }; continue }
            let name = decode(child.name ?? ""), v = try value(job, child, depth + 1)
            if groups[name] == nil { groups[name] = (o.count, [v]); o.append((name, v)) } else { groups[name]!.all.append(v) }
        }
        for g in groups.values where g.all.count > 1 { o[g.at].value = .array(g.all) }
        if o.isEmpty { return .string(text) }
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { o.append(("#text", .string(text))) }
        return .object(o)
    }

    private static func xml(_ name: String, _ v: Value, _ item: String) -> String {
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n" + element(name, v, item, "") + "\n"
    }

    private static func element(_ name: String, _ v: Value, _ item: String, _ pad: String) -> String {
        let tag = name == "" ? "_" : encode(name)
        var inside = ""
        switch v {
        case .object(let o) where !o.isEmpty: inside = "\n" + o.map { element($0.key, $0.value, "item", pad + "  ") + "\n" }.joined() + pad
        case .array(let a) where !a.isEmpty: inside = "\n" + a.map { element(item, $0, "item", pad + "  ") + "\n" }.joined() + pad
        case .string(let s): inside = String(String.UnicodeScalarView(s.unicodeScalars.map { $0.value >= 32 && $0.value < 0xFFFE || $0.value > 0xFFFF || [9, 10, 13].contains($0.value) ? $0 : "\u{FFFD}" }))
            .html.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "\r", with: "&#xD;", options: .literal)
        case .literal(let l): inside = l == "null" ? "" : l
        default: break
        }
        return pad + (inside == "" ? "<\(tag) />" : "<\(tag)>\(inside)</\(tag)>")
    }

    // Characters that XML doesn't allow in a name are written as _x0020_, the way .NET and Excel do it.
    private static func encode(_ name: String) -> String {
        var out = ""
        let all = Array(name.unicodeScalars)
        for (i, u) in all.enumerated() {
            let letter = u.properties.isAlphabetic || u == "_", more = u.properties.numericType != nil || u == "-" || u == "."
            let escape = u == "_" && String(String.UnicodeScalarView(all[i...])).has("^_x[0-9A-Fa-f]{4}_")
            if (letter || i > 0 && more) && !escape { out.unicodeScalars.append(u) }
            else { out += String(format: u.value > 0xFFFF ? "_x%08X_" : "_x%04X_", u.value) }
        }
        return out
    }

    private static func decode(_ name: String) -> String {
        var s = name, done = ""
        while let m = s.match("^(.*?)_x([0-9A-Fa-f]{8}|[0-9A-Fa-f]{4})_(.*)$"), let u = Unicode.Scalar(UInt32(m[2], radix: 16)!) { done += m[1] + String(Character(u)); s = m[3] }
        return done + s
    }

    // ---------------------------------------------------------------- Tables

    private static func readTable(_ job: Job, _ text: String) throws -> [[String]] {
        let s = Array(text.utf8)
        if let hint = text.match("\\A[sS][eE][pP]=([^\\r\\n\"])(\\r?\\n|\\r|\\z)"), let sep = hint[1].utf8.first, hint[1].utf8.count == 1 {   // Excel's way to name the separator
            return try cells(job, Array(s[hint[0].utf8.count...]), sep, false)
        }
        if job.from == "tsv" {
            let table = try cells(job, s, 9, true)
            if !table.contains(where: { $0.contains { $0.utf8.contains { $0 == 9 || $0 == 10 || $0 == 13 } } }) { return table }
            // A quoted value covers several cells or rows. If they line up better without it, the quotes were text (5" and 6").
            var lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
            while lines.count > 1, lines.last == "" { lines.removeLast() }
            let plain = lines.map { $0.components(separatedBy: "\t") }
            return plain[0].count > 1 && plain.allSatisfy { $0.count == plain[0].count } ? plain : table
        }
        // The separator is whichever is most common in the first line, outside quotes.
        let separators = Array(",;\t|".utf8)
        var counts = [0, 0, 0, 0], quote = false
        for c in s {
            if c == 34 { quote.toggle() }
            if quote { continue }
            if c == 10 || c == 13 { break }
            if let k = separators.firstIndex(of: c) { counts[k] += 1 }
        }
        return try cells(job, s, separators[counts.firstIndex(of: counts.max()!)!], false)
    }

    /// looseQuotes: a quote mark that isn't properly closed is text. Otherwise it means the file is damaged.
    private static func cells(_ job: Job, _ s: [UInt8], _ sep: UInt8, _ looseQuotes: Bool) throws -> [[String]] {
        var table: [[String]] = [], row: [String] = [], i = 0
        let ends = { (c: UInt8) in c == sep || c == 10 || c == 13 }
        while i < s.count {
            var cell: [UInt8] = []
            if s[i] == 34 {
                let start = i
                var closed = false
                i += 1
                while i < s.count && !closed {
                    if s[i] != 34 { cell.append(s[i]) }
                    else if i + 1 < s.count && s[i + 1] == 34 { cell.append(34); i += 1 }
                    else { closed = true }
                    i += 1
                }
                var next = i
                while next < s.count && s[next] == 32 { next += 1 }
                if !closed || next < s.count && !ends(s[next]) {
                    if looseQuotes { cell = []; i = start }
                    // Closed by the stray quote of a later row, it would swallow every row in between.
                    else if !closed || cell.contains(10) { throw Friendly("This file is damaged: a quoted value that starts on row \(table.count + 1) never ends.") }
                }
            }
            while i < s.count && !ends(s[i]) { cell.append(s[i]); i += 1 }
            row.append(String(decoding: cell, as: UTF8.self))
            if i < s.count && s[i] == sep { i += 1; if i < s.count { continue }; row.append("") }
            else if i < s.count { i += s[i] == 13 && i + 1 < s.count && s[i + 1] == 10 ? 2 : 1 }
            table.append(row)
            row = []
            try job.check()
        }
        return table
    }

    private static func writeTable(_ table: [[String]], _ sep: String) -> String {
        let special = Set(sep.utf8).union([34, 10, 13])
        return table.map { $0.map { c in c.utf8.contains(where: special.contains) ? "\"" + c.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : c }.joined(separator: sep) + "\r\n" }.joined()
    }

    private static func records(_ table: [[String]]) -> Value {
        var names: [String] = [], used = Set<String>()
        let headed = table[0].count
        for i in 0..<table.map(\.count).max()! {
            let given = i < headed && !table[0][i].trimmingCharacters(in: .whitespaces).isEmpty ? table[0][i] : "column\(i + 1)"
            names.append(unique(given, used.contains))
            used.insert(names[i])
        }
        return .array(table.dropFirst().filter { !(headed > 1 && $0 == [""]) }.map { r in   // [""] is a blank line
            .object((0..<max(headed, r.count)).map { (names[$0], .string($0 < r.count ? r[$0] : "")) })
        })
    }

    private static func unique(_ name: String, _ taken: (String) -> Bool) -> String {
        var s = name, i = 2
        while taken(s) { s = "\(name)_\(i)"; i += 1 }
        return s
    }

    private static func tabulate(_ value: Value) throws -> [[String]] {
        var items = [value]
        if case .array(let a) = value { items = a }
        // {"items": [{...}, {...}]} means the list.
        if case .object(let o) = value, o.count == 1, case .array(let a) = o[0].value, a.contains(where: \.isObject) { items = a }
        let rows: [[String]?] = items.map { if case .array(let a) = $0 { return a.map(cell) }; return nil }
        if !rows.isEmpty && !rows.contains(where: { $0 == nil }) { return rows.map { $0! } }

        var names: [String] = [], known = Set<String>(), records: [[String: String]] = []
        for item in items {
            var row: [String: String] = [:], order: [String] = []
            func flatten(_ prefix: String, _ o: [(key: String, value: Value)]) {
                for p in o {
                    if case .object(let child) = p.value, !child.isEmpty { flatten(prefix + p.key + ".", child); continue }
                    let name = unique(prefix + p.key) { row[$0] != nil }
                    row[name] = cell(p.value)
                    order.append(name)
                }
            }
            if case .object(let o) = item, !o.isEmpty { flatten("", o) } else { row["value"] = cell(item); order = ["value"] }
            for k in order where known.insert(k).inserted { names.append(k) }
            records.append(row)
        }
        if records.isEmpty { throw Friendly("There is nothing in this file to put in a table.") }
        return [names] + records.map { r in names.map { r[$0] ?? "" } }
    }

    private static func cell(_ v: Value) -> String {
        switch v {
        case .string(let s): return s
        case .literal(let l): return l == "null" ? "" : l
        default: return json(v, -1)
        }
    }
}
