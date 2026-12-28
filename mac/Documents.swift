import PDFKit
import WebKit

/// Word, Excel, PowerPoint, PDF, Markdown, HTML, e-books and plain text.
enum Documents {
    private static let soffice = "/Applications/LibreOffice.app/Contents/MacOS/soffice"
    private static let hasSoffice = { FileManager.default.isExecutableFile(atPath: soffice) }

    private static let texts = ["docx", "docm", "doc", "rtf", "odt"], markup = ["md", "markdown", "html", "htm", "epub", "rst", "tex", "ipynb", "org"]
    private static let containers = ["docx", "docm", "odt", "epub", "rtf"]

    // Best engine first: the first available route for a pair wins, and the menu follows this order.
    static let routes = [
        Route(from: texts, to: ["pdf", "docx", "odt", "rtf", "txt"], available: hasSoffice, run: libreOffice),
        Route(from: ["xlsx", "xls", "xlsm", "xlsb", "ods"], to: ["pdf", "xlsx", "ods", "csv", "html"], available: hasSoffice, run: libreOffice),
        Route(from: ["pptx", "ppt", "pptm", "ppsx", "odp"], to: ["pdf", "pptx", "odp"], available: hasSoffice, run: libreOffice),

        Route(from: ["pdf"], to: ["txt"], run: pdfText),
        Route(from: ["txt"], to: ["pdf", "docx", "html", "odt", "rtf", "epub"], run: plainText),
        Route(from: ["html", "htm"], to: ["pdf"]) { job in
            let html = try readText(job.inURL)
            try printPdf(job, html.match("<style|stylesheet", .caseInsensitive) == nil ? css + html : html, base: job.folder)
        },
        Route(from: markup + ["docx", "docm", "odt", "rtf", "doc"], to: ["pdf", "docx", "html", "md", "txt", "epub", "odt", "rtf"], run: viaPandoc),
    ]

    private static let locked = Friendly("This file is protected with a password. Save a copy without the password and try again.")

    static func checkFile(_ job: Job) throws {
        let zip = ["docx", "docm", "odt", "xlsx", "xlsm", "xlsb", "ods", "pptx", "pptm", "ppsx", "odp", "epub"].contains(job.from)
        guard zip || job.from == "pdf" else { return }
        let data = try Data(contentsOf: job.inURL, options: .mappedIfSafe)
        if zip && data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) {   // encrypted Office files are wrapped in the old container format
            if data.range(of: "EncryptedPackage".data(using: .utf16LittleEndian)!) != nil { throw locked }
        } else if zip ? !data.starts(with: Data("PK".utf8)) : data.prefix(1024).range(of: Data("%PDF-".utf8)) == nil {
            throw Friendly("This file is damaged, or it isn't really \(job.from.uppercased()).")
        } else if job.from.hasPrefix("od"), try job.run("/usr/bin/unzip", ["-p", job.input, "META-INF/manifest.xml"], timeout: 60, allowFailure: true).contains("encryption-data") {
            throw locked
        } else if job.from == "pdf" && data.range(of: Data("/Encrypt".utf8)) != nil { throw locked }
    }

    private static func pdfText(_ job: Job) throws {
        let pdf = try Images.openPdf(job)
        let text = (0..<pdf.pageCount).map { pdf.page(at: $0)?.string ?? "" }.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { throw Friendly("There is no text in this PDF. It is probably a scan.") }
        // PDFKit reports some common Chinese and Japanese characters as the look-alike radicals of old dictionaries.
        let plain = text.unicodeScalars.map { (0x2F00...0x2FD5).contains($0.value) ? String($0).precomposedStringWithCompatibilityMapping : String($0) }.joined()
        try Data((plain + "\n").utf8).write(to: job.outURL)
    }

    private static func libreOffice(_ job: Job) throws {
        try checkFile(job)
        let filter = job.to == "txt" ? "txt:Text (encoded):UTF8" : job.to == "csv" ? "csv:Text - txt - csv (StarCalc):44,34,76,1,,0,false,true,false,false,false,-1" : job.to   // -1: every sheet, as in-<name>.csv
        try job.run(soffice, ["-env:UserInstallation=" + job.dir.appendingPathComponent("lo").absoluteString, "--headless", "--norestore", "--convert-to", filter, "--outdir", ".", job.input], timeout: 600)
        let fm = FileManager.default, made = job.dir.appendingPathComponent("in." + job.to)
        if fm.fileExists(atPath: made.path) { try fm.moveItem(at: made, to: job.outURL) }
        if job.to != "csv" || fm.fileExists(atPath: job.outURL.path) { return }
        let sheets = try fm.contentsOfDirectory(atPath: job.dir.path).filter { $0.hasPrefix("in-") && $0.hasSuffix(".csv") }
            .filter { !(try readText(job.dir.appendingPathComponent($0))).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }   // no files for empty sheets
        if sheets.isEmpty { throw Friendly("There is no data in this workbook.") }
        for s in sheets { try fm.moveItem(at: job.dir.appendingPathComponent(s), to: sheets.count == 1 ? job.outURL : try job.outDir().appendingPathComponent(String(s.dropFirst(3)))) }
    }

    private static func viaPandoc(_ job: Job) throws {
        var input = job.input, from = job.from
        if from == "doc" {   // Pandoc can't read these, macOS can
            input = job.to == "docx" ? job.output : "word.docx"
            from = "docx"
            try job.run("/usr/bin/textutil", ["-convert", "docx", "-output", input, job.input], timeout: 300)
            if job.to == "docx" { return }
            if Job.size(job.dir.appendingPathComponent(input)) == 0 { throw Images.damaged(job) }
        }
        if job.to != "pdf" { try pandoc(job, input, from, job.to, job.output); return }
        try pandoc(job, input, from, "html5", "page.html")
        try printPdf(job, try readText(job.dir.appendingPathComponent("page.html")), base: job.dir)
    }

    private static func pandoc(_ job: Job, _ given: String, _ from: String, _ to: String, _ output: String) throws {
        try checkFile(job)
        let program = try Engine.pandoc.ensure(job), fm = FileManager.default
        var input = given
        if !containers.contains(from) {
            try Data(try readText(job.dir.appendingPathComponent(given)).utf8).write(to: job.dir.appendingPathComponent("source"))
            input = "source"
        }
        let folder = job.folder.path, split = folder.contains(":")   // --resource-path is a list, separated by ":". The filter goes to such a folder itself
        let lua = "\"" + folder.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        try Data(filter.replacingOccurrences(of: "\"SOURCE_FOLDER\"", with: split ? lua : "\".\"").utf8).write(to: job.dir.appendingPathComponent("safe.lua"))
        try Data(css.utf8).write(to: job.dir.appendingPathComponent("head.html"))
        let reader = ["docm": "docx", "md": "gfm", "markdown": "gfm", "htm": "html", "tex": "latex"][from] ?? from
        // The sandbox stops documents from reading other files or the internet. The filter lets in local pictures only.
        var args = ["--sandbox", "--standalone", "--wrap=none", "--lua-filter=safe.lua", "--resource-path=" + (split ? "." : folder),
                    "-M", "fallback=" + job.title, "-t", to == "txt" ? "plain" : to == "md" ? "gfm" : to, "-o", output, input]
        if to.hasPrefix("html") { args += ["--embed-resources", "--mathml", "-H", "head.html"] }
        if to == "md" && (containers.contains(from) || from == "ipynb") { args.append("--extract-media=images") }
        do { try job.run(program, args + ["-f", reader], timeout: 600) }
        catch let e as Friendly {
            if reader != "gfm" { throw e }
            try job.run(program, args + ["-f", "gfm-yaml_metadata_block"], timeout: 600)   // a "---" block on top that isn't valid YAML
        }
        let images = job.dir.appendingPathComponent("images")
        guard fm.fileExists(atPath: images.path) else { return }
        try fm.moveItem(at: images, to: try job.outDir().appendingPathComponent("images"))
        try fm.moveItem(at: job.dir.appendingPathComponent(output), to: try job.outDir().appendingPathComponent(job.title + ".md"))
    }

    private static func plainText(_ job: Job) throws {
        let text = try readText(job.inURL).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\u{0C}", with: "\n")
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw Friendly("This file is empty.") }
        if job.to == "html" || job.to == "pdf" {
            let page = "<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"><title>\(job.title.html)</title>\n\(css)</head><body><pre style=\"background:none;padding:0\">\n\(text.html)</pre></body></html>\n"
            if job.to == "html" { try Data(page.utf8).write(to: job.outURL) } else { try printPdf(job, page, base: job.dir) }
            return
        }
        let lines = text.html.replacingOccurrences(of: "\t", with: "    ").components(separatedBy: "\n").map { l in
            let rest = l.drop { $0 == " " }
            return String(repeating: "\u{A0}", count: l.count - rest.count) + rest
        }
        let blocks = lines.split { $0.trimmingCharacters(in: .whitespaces).isEmpty }.map { "<div class=\"line-block\">" + $0.joined(separator: "<br />") + "</div>\n" }
        try Data(blocks.joined().utf8).write(to: job.dir.appendingPathComponent("text.html"))
        try pandoc(job, "text.html", "html", job.to, job.output)
    }

    private static func printPdf(_ job: Job, _ html: String, base: URL) throws {
        let page = html.replacing("<meta\\b[^>]*>", " ")   // our own charset and rules, and no redirects
        let type = page.match("\\A\\s*<!doctype[^>]*>", .caseInsensitive)?[0] ?? ""
        let safe = (type == "" ? "<!DOCTYPE html>" : type) + "<meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; "
            + "img-src data: \(Printer.scheme):; font-src data: \(Printer.scheme):; style-src 'unsafe-inline' \(Printer.scheme):\">" + page.dropFirst(type.count)
        let done = DispatchSemaphore(value: 0)
        var printer: Printer!
        DispatchQueue.main.async { printer = Printer(safe, base, job.outURL) { done.signal() } }
        let giveUp = Date().addingTimeInterval(300)
        defer { DispatchQueue.main.async { printer?.close() } }
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            try job.check()
            if Date() > giveUp { throw Friendly("The conversion took too long and was stopped.") }
        }
        if let e = printer.error { throw Friendly("The page couldn't be turned into a PDF.", e.localizedDescription) }
    }

    // FORMAT "html5" means the page is only a step towards PDF, "html" is a page for the user.
    private static let filter = #"""
    local harmless = { sub=1, sup=1, kbd=1, mark=1, u=1, s=1, b=1, i=1, em=1, strong=1, small=1, del=1, ins=1 }
    local function parse(e) return pandoc.read(e.text, 'html', nil, {}).blocks end
    local function image(i)
      local src = i.src:gsub('%%(%x%x)', function(h) return string.char(tonumber(h, 16)) end)
      if src:match('^data:') or not (src:match('^%s*[/\\]') or src:match('^%s*%a[%w+.-]+:')) then return end
      if FORMAT == 'html' and src:match('^https?:') then
        local function quote(s) return s:gsub('&', '&amp;'):gsub('"', '&quot;'):gsub('<', '&lt;') end
        return pandoc.RawInline('html', '<img data-external="1" src="' .. quote(i.src) .. '" alt="' .. quote(pandoc.utils.stringify(i.caption)) .. '">')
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
      return pandoc.system.with_working_directory("SOURCE_FOLDER", function() return pandoc.mediabag.fill(doc:walk { Image = image }) end)
    end

    """#

    private static let css = """
    <style>
    body { font: 11pt/1.55 -apple-system, 'Helvetica Neue', sans-serif; color: #1f1f1f; max-width: 46em; margin: 2em auto; padding: 0 1em; overflow-wrap: break-word; }
    h1, h2, h3, h4 { line-height: 1.25; margin: 1.4em 0 .5em; break-after: avoid; }
    img { max-width: 100%; height: auto; }
    table { border-collapse: collapse; margin: 1em 0; }
    th, td { border: 1px solid #c8c8c8; padding: .3em .6em; text-align: left; vertical-align: top; }
    tr, img { break-inside: avoid; }
    pre { background: #f5f5f5; padding: .8em 1em; white-space: pre-wrap; }
    code, pre { font-family: Menlo, monospace; font-size: .92em; }
    blockquote { border-left: 3px solid #c8c8c8; margin-left: 0; padding-left: 1em; color: #555; }
    @media print { body { max-width: none; margin: 0; padding: 0; } }
    </style>

    """
}

/// Prints a page to PDF with WebKit. No scripts and no internet: the page can only load pictures, fonts and styles from this Mac, through this class.
private final class Printer: NSObject, WKNavigationDelegate, WKURLSchemeHandler {
    static let scheme = "fileeasy"
    let html: String, output: URL, done: () -> Void
    let window: NSWindow, web: WKWebView
    var error: Error?, started = false

    init(_ html: String, _ base: URL, _ output: URL, _ done: @escaping () -> Void) {
        self.html = html; self.output = output; self.done = done
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        config.preferences.shouldPrintBackgrounds = true
        let handler = Relay()
        config.setURLSchemeHandler(handler, forURLScheme: Printer.scheme)
        let frame = NSRect(x: 0, y: 0, width: 800, height: 1100)
        web = WKWebView(frame: frame, configuration: config)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        super.init()
        handler.printer = self
        window.contentView = web
        web.navigationDelegate = self
        var page = URLComponents()
        page.scheme = Printer.scheme
        page.host = "mac"
        page.path = base.path + "/"
        page.query = "page"
        web.load(URLRequest(url: page.url!))
    }

    private final class Relay: NSObject, WKURLSchemeHandler {   // the web view keeps its handler alive, so it shouldn't be the printer itself
        weak var printer: Printer?
        func webView(_ w: WKWebView, start task: WKURLSchemeTask) { printer?.webView(w, start: task) }
        func webView(_ w: WKWebView, stop task: WKURLSchemeTask) {}
    }

    func webView(_ w: WKWebView, stop task: WKURLSchemeTask) {}

    func webView(_ w: WKWebView, start task: WKURLSchemeTask) {
        let url = task.request.url!
        func answer(_ data: Data, _ type: String) {
            task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type, "Content-Length": String(data.count)])!)
            task.didReceive(data)
            task.didFinish()
        }
        if url.query == "page" { answer(Data(html.utf8), "text/html; charset=utf-8"); return }
        let ext = url.pathExtension.lowercased()
        let types = ["css": "text/css", "svg": "image/svg+xml", "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif", "webp": "image/webp", "avif": "image/avif",
                     "heic": "image/heic", "bmp": "image/bmp", "tif": "image/tiff", "tiff": "image/tiff", "ico": "image/x-icon", "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf"]
        guard let type = types[ext], let data = try? Data(contentsOf: URL(fileURLWithPath: url.path)) else { task.didFailWithError(URLError(.fileDoesNotExist)); return }
        answer(data, type)
    }

    func webView(_ w: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.targetFrame?.isMainFrame == true && action.request.url?.query == "page" && !started ? .allow : .cancel)
    }

    func webView(_ w: WKWebView, didFinish navigation: WKNavigation!) {
        if started { return }
        started = true
        let info = NSPrintInfo(dictionary: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: output])
        info.paperSize = Locale.current.measurementSystem == .us ? NSSize(width: 612, height: 792) : NSSize(width: 595, height: 842)
        info.topMargin = 45; info.bottomMargin = 45; info.leftMargin = 45; info.rightMargin = 45
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        let op = web.printOperation(with: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.view?.frame = NSRect(origin: .zero, size: info.paperSize)   // without a size, WebKit prints nothing
        op.runModal(for: window, delegate: self, didRun: #selector(printed(_:success:context:)), contextInfo: nil)
    }

    @objc func printed(_ op: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        if !success { error = Friendly("Printing failed.") }
        done()
    }

    func webView(_ w: WKWebView, didFail navigation: WKNavigation!, withError e: Error) { fail(e) }
    func webView(_ w: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError e: Error) { fail(e) }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { fail(Friendly("The page was too much for WebKit.")) }
    private func fail(_ e: Error) { if error == nil { error = e; done() } }
    func close() { web.stopLoading(); window.close() }
}
