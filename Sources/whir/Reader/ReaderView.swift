import AppKit
import UniformTypeIdentifiers

/// A file in a panel, to read while an agent writes it: Markdown set as a
/// document, anything else as code with line numbers. The file is watched, so
/// it always shows what is on disk.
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

    let page: QuietPage
    /// Shown as it is written, not set as a document. Links in a document lead
    /// only to others, so this never changes.
    private let isCode: Bool
    var web: PageView { page.web }
    private let back = ChromeButton(symbol: "chevron.left", label: "Back (⌘[)")
    private let forward = ChromeButton(symbol: "chevron.right", label: "Forward (⌘])")
    private let notice = NSTextField(wrappingLabelWithString: "")

    private struct Visit {
        var file: URL
        var position = 0.0
    }
    private var history: [Visit]
    private var index = 0

    /// What is on the page, so an update can be told from another document.
    private var shown: (file: URL, text: String)?
    private var stamp: Stamp?
    private var timer: Timer?
    private var needle = ""

    private static func limit(_ url: URL) -> (bytes: Int, name: String) {
        reads(url) ? (8 << 20, "8 MB") : (2 << 20, "2 MB")
    }
    /// What PictureFiles gives out.
    private static func isPicture(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    static let extensions = ["md", "markdown", "mdown", "mkd", "mdx"]
    static func reads(_ url: URL) -> Bool { url.isFileURL && extensions.contains(url.pathExtension.lowercased()) }

    init(file: URL, directory: String?) {
        self.file = file
        workingDirectory = directory
        isCode = !Self.reads(file)
        page = isCode
            ? QuietPage(scripts: ["markdown", "reader", "project"], styles: ["reader", "project"])
            : QuietPage(scripts: ["markdown", "reader"], styles: ["reader"])
        history = [Visit(file: file)]
        super.init(frame: .zero)
        wantsLayer = true

        page.onReady = { [weak self] in
            self?.shown = nil
            self?.refresh()
        }
        page.onLink = { [weak self] in self?.open($0) }
        web.onFocus = { [weak self] in self?.onFocus?() }
        back.onClick = { [weak self] in self?.goBack() }
        forward.onClick = { [weak self] in self?.goForward() }
        notice.alignment = .center
        notice.isHidden = true
        for view in [back, forward, web, notice] as [NSView] { addSubview(view) }

        refreshBar()
        paint()
        page.load()
        // Programs replace files as often as they write to them, which a watch
        // on the file itself would lose. Asking twice a second costs nothing.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { timer?.invalidate() }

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
        if isPicture(file) { return "" }
        let limit = limit(file), data: Data
        guard stamp.size <= limit.bytes else { throw CommandError("\(file.lastPathComponent) is too big to show (over \(limit.name))") }
        do { data = try Data(contentsOf: file) }
        catch { throw CommandError("could not read \(file.path): \(error.localizedDescription)") }
        guard !data.prefix(8000).contains(0) else { throw CommandError("\(file.lastPathComponent) isn't text") }
        return String(decoding: data, as: UTF8.self)
    }

    /// Show what is on disk, if that isn't what is on the page.
    func refresh() {
        guard page.isReady else { return }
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
        let isPicture = Self.isPicture(file)
        if isUpdate, shown?.text == text, !isPicture { return }
        shown = (file, text)
        show(notice: !isPicture && text.allSatisfy(\.isWhitespace) ? "This file is empty." : nil)
        let position = history[index].position
        let target = fragment
        fragment = nil
        let shownFile = file
        var address = QuietPage.address(of: file.path)
        // A new address, or WebKit would keep the old picture.
        if isPicture, let stamp { address += "?\(stamp.seconds).\(stamp.nanoseconds)" }
        let show = isCode
            ? "project.show('file', { path, text, address, isPicture }, isUpdate)" : "reader.show(text, address, isUpdate)"
        page.run(show, [
            "path": file.lastPathComponent, "text": text, "address": address, "isPicture": isPicture, "isUpdate": isUpdate,
        ]) { [weak self] _ in
            guard let self, self.file == shownFile else { return }
            if let target { self.page.run("return reader.go(target)", ["target": target]) }
            else if !isUpdate, position > 0 { self.page.run("reader.restore(y)", ["y": position]) }
            self.rendered += 1
        }
    }

    /// The heading a link asked for.
    private var fragment: String?
    /// Counts what has reached the page, for a command that waits for it.
    private(set) var rendered = 0
    var isSettled: Bool { page.isReady && (problem != nil || (shown?.file == file && rendered > 0 && stamp == Stamp(file))) }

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
        page.run("return reader.position()") { [weak self] position in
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
        case QuietPage.scheme where url.host == "doc":
            let fragment = url.fragment(percentEncoded: false)
            var target = URL(fileURLWithPath: url.path(percentEncoded: false)).standardizedFileURL
            if target == file {
                if let fragment { page.run("return reader.go(target)", ["target": fragment]) }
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
        page.clearSelection()
    }

    // MARK: - Layout

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        // Nowhere to go back to, nothing to show.
        let size = ChromeButton.size, bar = back.isHidden ? 0 : size + 8
        back.frame = NSRect(x: 8, y: 2, width: size, height: size)
        forward.frame = NSRect(x: 10 + size, y: 2, width: size, height: size)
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
        notice.textColor = Theme.current.secondary
    }

    private func refreshBar() {
        back.isHidden = history.count == 1
        forward.isHidden = back.isHidden
        back.isEnabled = canGoBack
        forward.isEnabled = canGoForward
        needsLayout = true
    }

    private func show(notice text: String?) {
        notice.stringValue = text ?? ""
        notice.isHidden = text == nil
        web.isHidden = text != nil
        needsLayout = true
    }
}
