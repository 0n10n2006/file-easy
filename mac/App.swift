import AppKit
import UniformTypeIdentifiers

@main
enum Program {
    static let delegate = AppDelegate()

    static func main() {
        setlocale(LC_CTYPE, "en_US.UTF-8")   // libarchive needs it for file names
        signal(SIGPIPE, SIG_IGN)
        let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-psn") && !$0.hasPrefix("-NS") && !$0.hasPrefix("-Apple") }
        let app = NSApplication.shared
        if args.isEmpty {
            app.delegate = delegate
            app.run()
            return
        }
        // Converting needs the main thread to be free: WebKit works there.
        app.setActivationPolicy(.prohibited)
        DispatchQueue.global().async { exit(command(Array(args))) }
        app.run()
    }

    private static func command(_ args: [String]) -> Int32 {
        do {
            switch (args[0], args.count) {
            case ("--convert", 3): print(try Job(URL(fileURLWithPath: args[2]), args[1]).execute().path)
            case ("--list", 1): for f in Formats.sources() { for t in Formats.targets(f) { print(f + "\t" + t) } }
            case ("--prefetch", 1): for e in Engine.all { print(try e.ensure(Job(URL(fileURLWithPath: "/prefetch"), ""))) }
            case ("--install", 1): print(try Setup.install().path)
            case ("--uninstall", 1): try Setup.uninstall()
            default:
                print("FileEasy --convert <format> <file> | --convert compress <file> | --list | --prefetch | --install | --uninstall")
                return 2
            }
            return 0
        } catch {
            print("ERROR " + describe(error))
            return 1
        }
    }
}

/// Copies the app to Applications, which is where macOS looks for right-click entries.
enum Setup {
    private static let fm = FileManager.default
    private static let places = [URL(fileURLWithPath: "/Applications"), fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    static var installed: Bool { places.contains { $0.path == Bundle.main.bundleURL.deletingLastPathComponent().path } }

    static func install() throws -> URL {
        if installed { refresh(Bundle.main.bundleURL); return Bundle.main.bundleURL }
        let home = fm.isWritableFile(atPath: places[0].path) ? places[0] : places[1]
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let target = home.appendingPathComponent("FileEasy.app"), fresh = home.appendingPathComponent(".FileEasy-new.app")
        try? fm.removeItem(at: fresh)
        try fm.copyItem(at: Bundle.main.bundleURL, to: fresh)
        // The person has already allowed this app to open. With the mark on, macOS would run the copy from a random place, without its menu.
        for item in [fresh.path] + (fm.subpaths(atPath: fresh.path) ?? []).map({ fresh.path + "/" + $0 }) { removexattr(item, "com.apple.quarantine", XATTR_NOFOLLOW) }
        if fm.fileExists(atPath: target.path) { _ = try fm.replaceItemAt(target, withItemAt: fresh) } else { try fm.moveItem(at: fresh, to: target) }
        refresh(target)
        return target
    }

    private static func refresh(_ app: URL) {
        LSRegisterURL(app as CFURL, true)
        NSUpdateDynamicServices()
    }

    static func uninstall() throws {
        try? fm.removeItem(at: Engine.home)
        for app in places.map({ $0.appendingPathComponent("FileEasy.app") }) where fm.fileExists(atPath: app.path) { try fm.removeItem(at: app) }
        NSUpdateDynamicServices()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var main: MainWindow?, progress: ProgressWindow?
    private var pending: [URL] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.mainMenu = menu()
        NSApp.servicesProvider = self
        // False when macOS started the app for a right-click or a dropped file.
        if n.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true { showMain() }
    }

    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { showMain(); return false }
    func application(_ app: NSApplication, open urls: [URL]) { choose(urls) }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard let progress, !progress.finished else { return .terminateNow }
        progress.cancel()   // it stops the converter and cleans up first
        return .terminateCancel
    }

    // Without a menu, Cmd+Q, Cmd+W and Cmd+C do nothing.
    private func menu() -> NSMenu {
        let bar = NSMenu(), app = NSMenu(), edit = NSMenu(title: "Edit")
        app.addItem(withTitle: "Hide FileEasy", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(withTitle: "Quit FileEasy", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        for m in [app, edit] { bar.addItem(withTitle: m.title, action: nil, keyEquivalent: "").submenu = m }
        return bar
    }

    // ---------------------------------------------------------------- Right-click entries, see NSServices in Info.plist

    @objc func convertFiles(_ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let files = urls(board)
        DispatchQueue.main.async { self.choose(files) }   // Finder waits until this returns
    }

    @objc func compressFiles(_ board: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let files = urls(board)
        DispatchQueue.main.async { self.start(files, Formats.compress) }
    }

    private func urls(_ board: NSPasteboard) -> [URL] {
        board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// Shows the formats at the mouse pointer.
    func choose(_ files: [URL]) {
        guard !files.isEmpty else { quitIfIdle(); return }
        let kinds = Set(files.map { $0.pathExtension.lowercased() })
        // A format is offered if every file can become it, or already is it.
        var targets = kinds.sorted().flatMap(Formats.targets)
        var seen = Set<String>()
        targets = targets.filter { t in seen.insert(t).inserted && kinds.allSatisfy { Formats.canon($0) == t || Formats.targets($0).contains(t) } }
        pending = files
        let menu = NSMenu()
        menu.autoenablesItems = false
        let name = files.count == 1 ? files[0].lastPathComponent : "\(files.count) files"
        let head = menu.addItem(withTitle: targets.isEmpty ? (files.count == 1 ? "FileEasy can't convert this kind of file" : "These files have no format in common") : "Convert \(name.count > 40 ? name.prefix(39) + "…" : name) to", action: nil, keyEquivalent: "")
        head.isEnabled = false
        for t in targets {
            let item = menu.addItem(withTitle: Formats.label(t), action: #selector(picked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = t
        }
        NSApp.activate(ignoringOtherApps: true)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        DispatchQueue.main.async { self.quitIfIdle() }   // nothing picked
    }

    @objc private func picked(_ item: NSMenuItem) { start(pending, item.representedObject as! String) }

    private func start(_ files: [URL], _ to: String) {
        guard !files.isEmpty else { quitIfIdle(); return }
        if progress == nil || !progress!.add(files, to) {
            let p = ProgressWindow { [weak self] p in if self?.progress === p { self?.progress = nil }; self?.quitIfIdle() }
            progress = p
            _ = p.add(files, to)
        }
    }

    func quitIfIdle() { if progress == nil && main == nil { NSApp.terminate(nil) } }

    private func showMain() {
        if main == nil { main = MainWindow(self) { [weak self] in self?.main = nil; NSApp.setActivationPolicy(.accessory); self?.quitIfIdle() } }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        main!.window.makeKeyAndOrderFront(nil)
    }
}

private func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, quiet: Bool = false) -> NSTextField {
    let l = NSTextField(wrappingLabelWithString: text)
    l.font = .systemFont(ofSize: size, weight: weight)
    l.isSelectable = false
    if quiet { l.textColor = .secondaryLabelColor }
    return l
}

private func makeWindow(_ views: [NSView], width: CGFloat, style: NSWindow.StyleMask) -> NSWindow {
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
    stack.widthAnchor.constraint(equalToConstant: width).isActive = true
    for v in views { v.widthAnchor.constraint(equalToConstant: width - 40).isActive = true }
    let w = NSWindow(contentRect: .zero, styleMask: style, backing: .buffered, defer: false)
    w.title = "FileEasy"
    w.isReleasedWhenClosed = false
    w.contentView = stack
    w.setContentSize(stack.fittingSize)
    w.center()
    return w
}

private func buttons(_ all: [NSButton]) -> NSStackView {
    let row = NSStackView(views: [NSView()] + all)   // the empty view pushes them to the right
    row.orientation = .horizontal
    return row
}

/// Works through the files one by one. The window only appears if that takes a moment, or if something went wrong.
final class ProgressWindow: NSObject, NSWindowDelegate {
    private let title = label("", size: 14, weight: .semibold), status = label("", quiet: true), bar = NSProgressIndicator()
    private let button = NSButton(title: "Cancel", target: nil, action: nil), copy = NSButton(title: "Copy Details", target: nil, action: nil)
    private let errors = NSTextView(), scroll = NSScrollView()
    private var window: NSWindow!
    private var waiting: [(URL, String)] = [], current: Job?, total = 0, done = 0, failures: [String] = [], details: [String] = [], compressOnly = true, cancelled = false
    private(set) var finished = false
    private let onClose: (ProgressWindow) -> Void

    init(_ onClose: @escaping (ProgressWindow) -> Void) {
        self.onClose = onClose
        super.init()
        for l in [title, status] { l.maximumNumberOfLines = 1; l.lineBreakMode = .byTruncatingMiddle }
        bar.isIndeterminate = true
        bar.minValue = 0
        bar.maxValue = 1
        errors.isEditable = false
        errors.drawsBackground = false
        errors.font = .systemFont(ofSize: 12)
        errors.autoresizingMask = .width
        errors.isVerticallyResizable = true
        scroll.documentView = errors
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.heightAnchor.constraint(equalToConstant: 130).isActive = true
        scroll.isHidden = true
        copy.isHidden = true
        button.keyEquivalent = "\u{1b}"
        for (b, action) in [(button, #selector(pressed)), (copy, #selector(copyDetails))] { b.target = self; b.action = action }
        window = makeWindow([title, status, bar, scroll, buttons([copy, button])], width: 440, style: [.titled, .closable, .miniaturizable])
        window.delegate = self
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if !self.finished { self.reveal() } }
    }

    private func reveal() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// False if this window is already on its way out.
    func add(_ files: [URL], _ to: String) -> Bool {
        if finished || cancelled { return false }
        waiting += files.map { ($0, to) }
        total += files.count
        if current == nil { next() }
        return true
    }

    private func next() {
        guard !cancelled, !waiting.isEmpty else { finish(); return }
        let (file, to) = waiting.removeFirst(), job = Job(file, to)
        if Formats.canon(job.from) == Formats.canon(job.to) { done += 1; next(); return }   // mixed selection, already the right type
        current = job
        compressOnly = compressOnly && job.small
        let plain = job.small ? "Compressing" : "Converting to " + Formats.label(job.to)
        title.stringValue = file.lastPathComponent
        status.stringValue = plain
        window.title = total > 1 ? "FileEasy: file \(done + 1) of \(total)" : "FileEasy"
        job.onStatus = { s in DispatchQueue.main.async { self.status.stringValue = s ?? plain } }
        var last = Date.distantPast, shown = 0.0
        job.onProgress = { p in   // called very often, so pass on what the eye can see
            if p >= 0 && shown >= 0 && Date().timeIntervalSince(last) < 0.05 { return }
            last = Date(); shown = p
            DispatchQueue.main.async { self.show(p) }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var problem: Error?
            do { _ = try job.execute() } catch { problem = error }
            DispatchQueue.main.async {
                if let problem, !(problem is Cancelled) {
                    self.failures.append(file.lastPathComponent + "\n" + problem.localizedDescription)
                    self.details.append(file.lastPathComponent + "\n" + describe(problem))
                }
                self.current = nil
                self.done += 1
                self.next()
            }
        }
    }

    private func show(_ p: Double) {
        if finished { return }
        bar.isIndeterminate = p < 0
        if p < 0 { bar.startAnimation(nil) } else { bar.doubleValue = p }
    }

    private func finish() {
        finished = true
        if failures.isEmpty || cancelled { window.delegate = nil; window.close(); onClose(self); return }
        title.stringValue = (total == 1 ? "This file " : "\(failures.count) of \(total) files ") + (compressOnly ? "couldn't be made smaller" : total == 1 ? "wasn't converted" : "weren't converted")
        window.title = "FileEasy"
        errors.string = failures.joined(separator: "\n\n")
        status.isHidden = true
        bar.isHidden = true
        scroll.isHidden = false
        copy.isHidden = false
        button.title = "Close"
        window.setContentSize(window.contentView!.fittingSize)
        reveal()
    }

    func cancel() {
        cancelled = true
        title.stringValue = "Cancelling"
        button.isEnabled = false
        current?.cancel()
    }

    @objc private func pressed() { if finished { window.performClose(nil) } else { cancel() } }

    @objc private func copyDetails() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(details.joined(separator: "\n\n"), forType: .string)
        copy.title = "Copied"
    }

    // Closing mid-conversion means cancel: wait for the converter to stop and clean up, then really close.
    func windowShouldClose(_ w: NSWindow) -> Bool { if !finished { cancel() }; return finished }
    func windowWillClose(_ n: Notification) { onClose(self) }
}

final class MainWindow: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow!
    private let owner: AppDelegate, onClose: () -> Void

    init(_ owner: AppDelegate, _ onClose: @escaping () -> Void) {
        self.owner = owner
        self.onClose = onClose
        super.init()
        let on = Setup.installed
        let title = label(on ? "FileEasy is ready" : "Convert and compress from the right-click menu", size: 16, weight: .semibold)
        let text = label(on ? "Right-click a file in Finder, open Services (or Quick Actions) at the bottom of the menu, then choose Convert with FileEasy or Compress with FileEasy. The new file appears next to the original."
                            : "Everything happens on this Mac. Nothing is uploaded. Install puts FileEasy in your Applications folder and adds it to Finder's right-click menu.", quiet: true)
        func button(_ title: String, _ action: Selector) -> NSButton { NSButton(title: title, target: self, action: action) }
        let row = on ? [button("Uninstall", #selector(uninstall)), button("Menu Settings", #selector(settings)), button("Choose Files…", #selector(open))]
                     : [button("Choose Files…", #selector(open)), button("Install", #selector(install))]
        row.last!.keyEquivalent = "\r"
        window = makeWindow([title, text, buttons(row)], width: 460, style: [.titled, .closable, .miniaturizable])
        window.delegate = self
    }

    @objc private func open() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.message = "Choose the files to convert"
        if p.runModal() == .OK { owner.choose(p.urls) }
    }

    @objc private func settings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts")!) }

    @objc private func install() {
        do {
            let app = try Setup.install()
            let how = NSWorkspace.OpenConfiguration()
            how.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: app, configuration: how) { _, _ in DispatchQueue.main.async { NSApp.terminate(nil) } }
        } catch { NSAlert(error: error).runModal() }
    }

    @objc private func uninstall() {
        let a = NSAlert()
        a.messageText = "Remove FileEasy and its converters?"
        a.informativeText = "Your files are not touched."
        a.addButton(withTitle: "Remove")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        do { try Setup.uninstall(); NSApp.terminate(nil) } catch { NSAlert(error: error).runModal() }
    }

    func windowWillClose(_ n: Notification) { onClose() }
}
