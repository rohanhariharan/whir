import AppKit
import UniformTypeIdentifiers
import WebKit

/// A Markdown file in a panel, to read while an agent writes it. The file is
/// watched, so it always shows what is on disk.
final class ReaderView: NSView, PaneContent {
    var onFocus: (() -> Void)?
    var onExit: (() -> Void)?
    var onSearch: ((_ current: Int?, _ total: Int) -> Void)?
    /// A link to a web page was clicked.
    var onOpenPage: ((URL) -> Void)?

    private(set) var file: URL
    /// Why the file can't be shown, or is out of date.
    private(set) var problem: String?
    let workingDirectory: String?

    let web: PageView
    private let back = ChromeButton(symbol: "chevron.left", label: "Back (⌘[)")
    private let forward = ChromeButton(symbol: "chevron.right", label: "Forward (⌘])")
    private let path = NSTextField(labelWithString: "")
    private let notice = NSTextField(wrappingLabelWithString: "")

    private struct Visit {
        var file: URL
        var position = 0.0
    }
    private var history: [Visit]
    private var index = 0

    /// The page that documents are put into has loaded.
    private var isReady = false
    /// What is on the page, so an update can be told from another document.
    private var shown: (file: URL, text: String)?
    private var stamp: Stamp?
    private var timer: Timer?
    private var needle = ""

    /// Where a document's scripts would be, if it could have any.
    private static let world = WKContentWorld.world(name: "whir-reader")
    static let scheme = "whir-doc"
    private static let sizeLimit = 8 * 1024 * 1024

    static let extensions = ["md", "markdown", "mdown", "mkd", "mdx"]
    static func reads(_ url: URL) -> Bool { url.isFileURL && extensions.contains(url.pathExtension.lowercased()) }

    init(file: URL, directory: String?) {
        self.file = file
        workingDirectory = directory
        history = [Visit(file: file)]
        web = PageView(frame: .zero, configuration: Self.makeConfiguration())
        super.init(frame: .zero)
        wantsLayer = true

        web.navigationDelegate = self
        web.allowsMagnification = true
        web.onFocus = { [weak self] in self?.onFocus?() }
        back.onClick = { [weak self] in self?.goBack() }
        forward.onClick = { [weak self] in self?.goForward() }
        path.font = .systemFont(ofSize: 12.5)
        path.lineBreakMode = .byTruncatingHead
        path.isSelectable = false
        notice.alignment = .center
        notice.isHidden = true
        for view in [back, forward, path, web, notice] as [NSView] { addSubview(view) }

        refreshBar()
        paint()
        loadPage()
        // Programs replace files as often as they write to them, which a watch
        // on the file itself would lose. Asking twice a second costs nothing.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { timer?.invalidate() }

    private static func makeConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        // A document is only ever read. This is about its own scripts, not ours.
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.inactiveSchedulingPolicy = .none
        configuration.setURLSchemeHandler(PictureFiles(), forURLScheme: scheme)
        for name in ["markdown", "reader"] {
            configuration.userContentController.addUserScript(WKUserScript(
                source: resource(name, "js"), injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world
            ))
        }
        return configuration
    }

    private static func resource(_ name: String, _ type: String) -> String {
        Bundle.module.url(forResource: name, withExtension: type).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    /// An empty page that may load pictures through Whir and nothing else.
    private func loadPage() {
        isReady = false
        shown = nil
        web.loadHTMLString("""
            <!doctype html><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(Self.scheme): data:; style-src 'nonce-whir'; base-uri 'none'; form-action 'none'">
            <style nonce="whir">:root { color-scheme: light dark; \(Self.colors(Theme(isDark: false))) }
            @media (prefers-color-scheme: dark) { :root { \(Self.colors(Theme(isDark: true))) } }
            \(Self.resource("reader", "css"))</style><article></article>
            """, baseURL: URL(string: "\(Self.scheme)://page/"))
    }

    private static func colors(_ theme: Theme) -> String {
        let named = Palette.ansi(dark: theme.isDark)
        let values: [(String, String)] = [
            ("ink", theme.ink.css), ("pane", theme.pane.css), ("secondary", theme.secondary.css), ("tertiary", theme.tertiary.css),
            ("raised", (theme.isDark ? theme.selected : theme.chrome).css), ("line", theme.selected.css),
            ("accent", theme.cursor.css), ("selection", theme.selection.css), ("match", theme.match.css),
        ] + zip(["red", "green", "yellow", "blue", "magenta", "cyan"], 1...).map { ($0, Palette.hex(named[$1]).css) }
        return values.map { "--\($0): \($1);" }.joined(separator: " ")
    }

    // MARK: - Reading the file

    /// Enough to notice any change, including a file put in this one's place.
    private struct Stamp: Equatable {
        var inode: ino_t, size: off_t, seconds: Int, nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    static func text(of file: URL) throws -> String {
        guard let stamp = Stamp(file) else {
            throw CommandError("there is no file at \(file.path)")
        }
        guard stamp.size <= sizeLimit else { throw CommandError("\(file.lastPathComponent) is too big to show (over 8 MB)") }
        do { return String(decoding: try Data(contentsOf: file), as: UTF8.self) }
        catch { throw CommandError("could not read \(file.path): \(error.localizedDescription)") }
    }

    /// Show what is on disk, if that isn't what is on the page.
    func refresh() {
        guard isReady else { return }
        let now = Stamp(file)
        let isUpdate = shown?.file == file
        if isUpdate, now == stamp, now != nil { return }
        guard now != nil || !isUpdate else {
            // Gone, perhaps only until its new version lands. Keep the words.
            if stamp != nil { stamp = nil; problem = "deleted"; refreshBar() }
            return
        }
        // A program that rewrites a file empties it first.
        if isUpdate, now?.size == 0, stamp?.size != 0, !wasEmpty { wasEmpty = true; return }
        wasEmpty = false
        stamp = now
        do {
            let text = try Self.text(of: file)
            problem = nil
            put(text, isUpdate: isUpdate)
        } catch {
            problem = (error as? CommandError)?.message ?? error.localizedDescription
            show(notice: problem)
        }
        refreshBar()
    }

    private var wasEmpty = false

    private func put(_ text: String, isUpdate: Bool) {
        if isUpdate, shown?.text == text { return }
        shown = (file, text)
        show(notice: text.allSatisfy(\.isWhitespace) ? "This file is empty." : nil)
        let position = history[index].position
        let target = fragment
        fragment = nil
        let shownFile = file
        run("reader.show(text, address, isUpdate)", ["text": text, "address": Self.address(of: file), "isUpdate": isUpdate]) { [weak self] _ in
            guard let self, self.file == shownFile else { return }
            if let target { self.run("return reader.go(target)", ["target": target]) }
            else if !isUpdate, position > 0 { self.run("reader.restore(y)", ["y": position]) }
            self.rendered += 1
        }
    }

    /// The heading a link asked for.
    private var fragment: String?
    /// Counts what has reached the page, for a command that waits for it.
    private(set) var rendered = 0
    var isSettled: Bool { isReady && (problem != nil || (shown?.file == file && rendered > 0 && stamp == Stamp(file))) }

    private static func address(of file: URL) -> String {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "doc"
        parts.path = file.path
        return parts.string ?? "\(scheme)://doc/"
    }

    private func run(_ body: String, _ arguments: [String: Any] = [:], _ done: ((Any?) -> Void)? = nil) {
        web.callAsyncJavaScript(body, arguments: arguments, in: nil, in: Self.world) { done?(try? $0.get()) }
    }

    // MARK: - Going places

    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index < history.count - 1 }
    func goBack() { if canGoBack { move(to: index - 1) } }
    func goForward() { if canGoForward { move(to: index + 1) } }

    private func move(to next: Int) {
        leave { [self] in
            guard history.indices.contains(next) else { return }
            index = next
            turn(to: history[next].file)
        }
    }

    private func follow(_ next: URL, fragment: String?) {
        leave { [self] in
            history.removeSubrange((index + 1)...)
            history.append(Visit(file: next))
            index += 1
            self.fragment = fragment
            turn(to: next)
        }
    }

    /// Remember the place on the page, then go.
    private func leave(_ then: @escaping () -> Void) {
        let leaving = index
        run("return reader.position()") { [weak self] position in
            guard let self, self.index == leaving else { return }
            self.history[leaving].position = position as? Double ?? 0
            then()
        }
    }

    private func turn(to next: URL) {
        file = next
        stamp = nil
        shown = nil
        problem = nil
        refresh()
    }

    /// A link in the document. Nothing here runs or opens a file: others are
    /// only pointed out in Finder, as they are from a terminal.
    private func open(_ url: URL) {
        switch url.scheme?.lowercased() {
        case "http", "https": onOpenPage?(url)
        case "mailto": NSWorkspace.shared.open(url)
        case Self.scheme where url.host == "doc":
            let fragment = url.fragment(percentEncoded: false)
            var target = URL(fileURLWithPath: url.path(percentEncoded: false)).standardizedFileURL
            if target == file {
                if let fragment { run("return reader.go(target)", ["target": fragment]) }
                return
            }
            // Agents write `main.swift:12`.
            if !FileManager.default.fileExists(atPath: target.path),
               let line = target.path.range(of: #"(:\d+)+$"#, options: .regularExpression) {
                target = URL(fileURLWithPath: String(target.path[..<line.lowerBound]))
            }
            guard FileManager.default.fileExists(atPath: target.path) else { return NSSound.beep() }
            if Self.reads(target) { follow(target, fragment: fragment) }
            else { NSWorkspace.shared.activateFileViewerSelecting([target]) }
        default: break
        }
    }

    // MARK: - PaneContent

    var title: String { file.lastPathComponent }
    var keyboardTarget: NSView { web }

    func shutDown() {
        timer?.invalidate()
        web.stopLoading()
    }

    func settle() {}

    func look(for text: String) {
        needle = text
        guard !text.isEmpty else { onSearch?(nil, 0); return }
        selectMatch(older: false)
    }

    func selectMatch(older: Bool) {
        web.find(needle, backwards: older) { [weak self] found in self?.onSearch?(nil, found ? -1 : 0) }
    }

    func endSearch() {
        needle = ""
        run("getSelection().removeAllRanges()")
    }

    /// For tests: run one of the functions in reader.js, or look at the page.
    @MainActor
    func inspect(_ code: String) async throws -> String {
        let value = try await web.callAsyncJavaScript("return String(\(code))", arguments: [:], in: nil, contentWorld: Self.world)
        return value as? String ?? ""
    }

    @MainActor
    func picture() async throws -> NSImage {
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = !isHiddenOrHasHiddenAncestor
        return try await web.takeSnapshot(configuration: configuration)
    }

    // MARK: - Layout

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        let bar = BrowserView.barHeight, size = ChromeButton.size
        var x: CGFloat = 14
        if !back.isHidden {
            back.frame = NSRect(x: 8, y: (bar - size) / 2, width: size, height: size)
            forward.frame = NSRect(x: 10 + size, y: (bar - size) / 2, width: size, height: size)
            x = 18 + size * 2
        }
        let height = ceil(path.intrinsicContentSize.height)
        path.frame = NSRect(x: x, y: ((bar - height) / 2).rounded(), width: max(0, bounds.width - x - 14), height: height)
        web.frame = NSRect(x: 0, y: bar, width: bounds.width, height: max(0, bounds.height - bar))
        let width = min(420, bounds.width - 48)
        notice.frame = NSRect(
            x: (bounds.width - width) / 2, y: bounds.height * 0.4, width: width,
            height: notice.sizeThatFits(NSSize(width: width, height: 400)).height
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        layer?.backgroundColor = Theme.current.pane.cgColor
        web.underPageBackgroundColor = Theme.current.pane
        path.textColor = Theme.current.secondary
        notice.textColor = Theme.current.secondary
    }

    private func refreshBar() {
        back.isHidden = history.count == 1
        forward.isHidden = back.isHidden
        back.isEnabled = canGoBack
        forward.isEnabled = canGoForward
        let name = (file.path as NSString).abbreviatingWithTildeInPath
        path.stringValue = problem == "deleted" ? "\(name) (deleted)" : name
        path.toolTip = file.path
        needsLayout = true
    }

    private func show(notice text: String?) {
        notice.stringValue = text ?? ""
        notice.isHidden = text == nil
        web.isHidden = text != nil
        needsLayout = true
    }
}

extension ReaderView: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if action.navigationType == .linkActivated {
            decisionHandler(.cancel)
            if let url = action.request.url { open(url) }
            return
        }
        // Only ever the empty page.
        decisionHandler(action.request.url?.absoluteString == "\(Self.scheme)://page/" ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isReady = true
        shown = nil
        refresh()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loadPage() }
}

/// Gives a document the pictures it names, and no other kind of file.
private final class PictureFiles: NSObject, WKURLSchemeHandler {
    private var active = Set<ObjectIdentifier>()

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        active.insert(id)
        let url = task.request.url!
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Self.picture(at: url)
            DispatchQueue.main.async {
                guard self.active.remove(id) != nil else { return }
                guard let found else { return task.didFailWithError(URLError(.resourceUnavailable)) }
                task.didReceive(URLResponse(url: url, mimeType: found.type, expectedContentLength: found.data.count, textEncodingName: nil))
                task.didReceive(found.data)
                task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { active.remove(ObjectIdentifier(task)) }

    private static func picture(at url: URL) -> (data: Data, type: String)? {
        let file = URL(fileURLWithPath: url.path(percentEncoded: false))
        guard url.host == "doc", let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image),
              let mime = type.preferredMIMEType,
              let values = try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, values.fileSize ?? 0 < 64 * 1024 * 1024,
              let data = try? Data(contentsOf: file) else { return nil }
        return (data, mime)
    }
}

private extension NSColor {
    var css: String {
        let color = usingColorSpace(.sRGB) ?? self
        let parts = [color.redComponent, color.greenComponent, color.blueComponent].map { String(Int(($0 * 255).rounded())) }
        return "rgb(\(parts.joined(separator: " ")))"
    }
}
