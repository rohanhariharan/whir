import AppKit
import CoreServices
import WebKit

/// The project you are in: what has changed, its files, its history, and its
/// pull requests if GitHub's `gh` is signed in. It only looks: nothing here
/// changes the project. Beside a line of a diff you can write what should be
/// different, and send that to an agent.
final class ProjectView: NSView, PaneContent {
    enum Tab: String, CaseIterable {
        case changes = "Changes", files = "Files", history = "History", branches = "Branches", pulls = "Pull Requests"
    }

    /// Whether a folder is in this project, as far as we know yet.
    func contains(_ other: String) -> Bool {
        guard let root = repository?.root else { return other == folder }
        // Over there, by name only.
        if host != nil { return other == root || other.hasPrefix(root + "/") }
        let top = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        var at = URL(fileURLWithPath: other).resolvingSymlinksInPath()
        // The nearest one counts: a project can have another inside it.
        while at.path != top {
            if at.path == "/" || FileManager.default.fileExists(atPath: at.appendingPathComponent(".git").path) { return false }
            at.deleteLastPathComponent()
        }
        return true
    }

    private enum Screen: Equatable {
        case tab(Tab), commit(String), branch(String), pull(Int)
    }

    var onFocus: (() -> Void)?
    var onExit: (() -> Void)?
    var onSearch: ((_ current: Int?, _ total: Int) -> Void)?
    /// A web page or a document was asked for.
    var onOpenPage: ((URL) -> Void)?
    /// A file of the project was chosen.
    var onOpenFile: ((URL) -> Void)?
    /// Run this in a terminal of its own.
    var onRun: ((String) -> Void)?

    // Comments: see ReviewComments.
    struct Reviewer: Equatable {
        var pane: String
        var name: String
    }
    /// Who they could go to.
    var reviewers: [Reviewer] = [] { didSet { if oldValue != reviewers { showReviewers() } } }
    /// Send this to the agent in a pane. Nil if it went, or why it didn't.
    var onSend: ((_ text: String, _ pane: String) -> String?)?
    private(set) var hasComments = false
    /// By project, so they outlast the pane they were written in.
    private static var comments: [String: [[String: Any]]] = [:]

    let folder: String
    /// The computer the project is on, if it isn't this Mac.
    let host: RemoteHost?
    private(set) var repository: Repository?
    /// What changes are counted from. Nil is the last commit.
    private(set) var base: String?
    private(set) var problem: String?

    let page = QuietPage(scripts: ["markdown", "reader", "project"], styles: ["reader", "project"])
    private let back = ChromeButton(symbol: "chevron.left", label: "Back (⌘[)")
    private let tabs = TabStrip(Tab.allCases.map(\.rawValue))

    /// Where you have been, with the place on each page. The last is on screen.
    private var trail: [(screen: Screen, position: Double)] = [(.tab(.changes), 0)]
    private var screen: Screen { trail.last!.screen }
    /// What the page shows now, so that a newer version replaces only parts.
    private var shown: Screen?
    private var commitCount = 50
    private var work: Task<Void, Never>?
    private var watcher: FolderWatcher?
    private var isStale = false
    private var lastTook: TimeInterval = 0
    private var signIn: Timer?
    private var needle = ""
    private(set) var isSettled = false

    init(folder: String, base: String? = nil, host: RemoteHost? = nil) {
        self.folder = folder
        self.host = host
        self.base = base
        super.init(frame: .zero)
        wantsLayer = true
        page.web.onFocus = { [weak self] in self?.onFocus?() }
        page.onReady = { [weak self] in
            self?.shown = nil
            self?.hasRestored = false
            self?.refresh()
        }
        page.onMessage = { [weak self] in self?.heard($0) }
        page.onLink = { [weak self] in self?.follow($0) }
        back.onClick = { [weak self] in self?.goBack() }
        tabs.onChoose = { [weak self] in self?.choose(Tab.allCases[$0]) }
        for view in [back, tabs, page.web] as [NSView] { addSubview(view) }
        refreshBar()
        paint()
        page.load()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        signIn?.invalidate()
        poll?.invalidate()
    }

    // MARK: - Loading

    private struct Page {
        var name: String
        var data: [String: Any]

        static func message(_ title: String?, _ text: String?, link: String = "", button: String? = nil, picture: String = "") -> Page {
            Page(name: "message", data: [
                "title": title as Any, "text": text as Any, "link": link, "button": button as Any, "picture": picture,
            ].compactMapValues { ($0 as? String) })
        }
    }

    /// Read whatever is on screen again.
    func refresh() {
        guard page.isReady else { return }
        work?.cancel()
        isStale = false
        isSettled = false
        let wanted = screen, position = trail.last!.position, started = Date()
        work = Task { @MainActor [weak self] in
            guard let self else { return }
            let page: Page
            do {
                if self.repository == nil {
                    let found = try await Repository.find(in: self.folder, on: self.host)
                    self.repository = found
                    self.watch(found)
                }
                page = try await self.read(wanted, from: self.repository!)
                self.problem = nil
            } catch {
                let words = (error as? CommandError)?.message ?? error.localizedDescription
                self.problem = words
                page = .message(nil, words)
            }
            guard !Task.isCancelled, self.screen == wanted else { return }
            self.lastTook = Date().timeIntervalSince(started)
            let isUpdate = self.shown == wanted
            self.shown = wanted
            if !self.hasRestored, let root = self.repository?.root {
                self.hasRestored = true
                if let kept = Self.comments[root] { self.page.run("project.restore(notes)", ["notes": kept]) }
            }
            self.page.run("project.show(name, data, isUpdate)", ["name": page.name, "data": page.data, "isUpdate": isUpdate]) { [weak self] _ in
                guard let self, self.shown == wanted else { return }
                if !isUpdate, position > 0 { self.page.run("reader.restore(y)", ["y": position]) }
                self.isSettled = true
            }
        }
    }

    private func read(_ screen: Screen, from repository: Repository) async throws -> Page {
        switch screen {
        case .tab(.changes): return Page(name: "changes", data: try await repository.overview(since: base))
        case .tab(.files): return Page(name: "files", data: try await repository.files())
        case .tab(.history): return Page(name: "history", data: try await repository.history(count: commitCount))
        case .tab(.branches): return Page(name: "branches", data: try await repository.branches())
        case let .branch(name): return Page(name: "history", data: try await repository.history(of: name, count: commitCount))
        case let .commit(id): return Page(name: "commit", data: try await repository.show(commit: id))
        case .tab(.pulls) where host != nil, .pull where host != nil:
            return .message(nil, "Pull requests show for projects on this Mac.")
        case .tab(.pulls): return await github { Page(name: "pulls", data: try await GitHub.pulls(in: repository.root)) }
        case let .pull(number): return await github { Page(name: "pull", data: try await GitHub.pull(number, in: repository.root)) }
        }
    }

    private func github(_ read: () async throws -> Page) async -> Page {
        do { return try await read() } catch GitHub.Problem.signedOut {
            return .message(
                "Set up GitHub access", "Sign in to see pull requests, their checks and their changes.",
                link: "login", button: "Authenticate", picture: "github"
            )
        } catch GitHub.Problem.notInstalled {
            return .message(
                "Set up GitHub access", "Whir uses gh, GitHub’s own tool, to see pull requests. Install it, then come back here to sign in.",
                link: "install", button: "Get gh", picture: "github"
            )
        } catch GitHub.Problem.notOnGitHub {
            return .message(nil, "This project isn’t on GitHub.")
        } catch let GitHub.Problem.other(words) {
            return .message("GitHub didn’t answer", words, link: "retry", button: "Try Again")
        } catch { return .message(nil, error.localizedDescription) }
    }

    /// Signing in happens in a terminal and a browser, between you and GitHub.
    private func authenticate() {
        guard let gh = Tool.gh else { return refresh() }
        // The same gh that Whir asks, whatever the shell would have found.
        onRun?("\(TerminalView.quoted(gh.url.path)) auth login --hostname github.com --web")
        signIn?.invalidate()
        let folder = folder, end = Date().addingTimeInterval(900)
        signIn = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] timer in
            guard let self, Date() < end else { return timer.invalidate() }
            Task { @MainActor [weak self] in
                guard await GitHub.isSignedIn(in: folder), let self, timer.isValid else { return }
                timer.invalidate()
                if self.screen == .tab(.pulls) { self.refresh() }
            }
        }
    }

    // MARK: - Keeping up

    private var poll: Timer?

    private func watch(_ repository: Repository) {
        guard repository.host != nil else {
            watcher = FolderWatcher(repository.watched) { [weak self] in self?.filesChanged() }
            return
        }
        // Files over there can't be watched from here, so they are looked at
        // again every few seconds, and only while the pane is on screen.
        poll = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isHiddenOrHasHiddenAncestor, self.window != nil, self.work == nil || self.isSettled else { return }
                self.filesChanged()
            }
        }
    }

    private func filesChanged() {
        switch screen {
        // What GitHub has doesn't depend on files here, and commits don't change.
        case .tab(.pulls), .pull, .commit: return
        default: break
        }
        guard !isStale else { return }
        isStale = true
        // Builds touch files all the time, so a slow project gets more rest.
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.3, lastTook * 3)) { [weak self] in self?.catchUp() }
    }

    private func catchUp() {
        guard isStale, !isHiddenOrHasHiddenAncestor else { return }
        refresh()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        catchUp()
    }

    // MARK: - Going places

    func choose(_ tab: Tab) {
        problem = nil
        trail = [(.tab(tab), 0)]
        shown = nil
        refreshBar()
        refresh()
    }

    /// Show what has changed. If that is already on screen, keep your place.
    func compare(with base: String?) {
        guard base != self.base || screen != .tab(.changes) else { return refresh() }
        self.base = base
        choose(.changes)
    }

    private func go(to next: Screen) {
        page.run("return reader.position()") { [weak self] position in
            guard let self, self.screen != next else { return }
            self.trail[self.trail.count - 1].position = position as? Double ?? 0
            self.trail.append((next, 0))
            self.refreshBar()
            self.refresh()
        }
    }

    var canGoBack: Bool { trail.count > 1 }
    func goBack() {
        guard canGoBack else { return }
        trail.removeLast()
        shown = nil
        refreshBar()
        refresh()
    }

    private func follow(_ url: URL) {
        guard url.scheme == QuietPage.scheme else {
            if url.scheme == "mailto" { NSWorkspace.shared.open(url) } else { onOpenPage?(url) }
            return
        }
        let parts = url.path(percentEncoded: true).split(separator: "/", omittingEmptySubsequences: true).map { $0.removingPercentEncoding ?? "" }
        guard url.host == "act", let action = parts.first else { return }
        let value = parts.count > 1 ? parts[1] : ""
        switch action {
        case "jump": page.run("project.jump(path)", ["path": value])
        case "expand": page.run("project.expand(path)", ["path": value])
        case "commit": go(to: .commit(value))
        case "pull": if let number = Int(value) { go(to: .pull(number)) }
        case "file" where host != nil:
            guard let repository else { return }
            Task { @MainActor [weak self] in
                do { self?.onOpenFile?(try await Self.copy(value, of: repository)) } catch { NSSound.beep() }
            }
        case "file":
            guard let root = repository?.root else { return }
            let file = URL(fileURLWithPath: root).appendingPathComponent(value).standardizedFileURL
            if FileManager.default.fileExists(atPath: file.path) { onOpenFile?(file) } else { NSSound.beep() }
        case "diff": page.run("project.toggle(path)", ["path": value])
        case "branch": go(to: .branch(value))
        case "base": compare(with: nil)
        case "older": commitCount += 200; refresh()
        case "login": authenticate()
        case "install": onOpenPage?(URL(string: "https://cli.github.com")!)
        case "retry": shown = nil; refresh()
        default: break
        }
    }

    /// A file over there, read into a copy here that is only for looking at.
    private static func copy(_ path: String, of repository: Repository) async throws -> URL {
        let data = try await repository.text(of: path)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let place = caches.appendingPathComponent("whir/far/\(repository.host?.name ?? "here")\(repository.root)/\(path)").standardizedFileURL
        guard place.path.hasPrefix(caches.path + "/whir/far/") else { throw CommandError("not a path in the project") }
        try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: place)
        return place
    }

    // MARK: - Comments

    private var hasRestored = false

    private func heard(_ message: [String: Any]) {
        guard let notes = message["notes"] as? [[String: Any]] else { return }
        let comments = notes.compactMap(ReviewComment.init)
        if let pane = message["send"] as? String {
            guard !comments.isEmpty, let onSend else { return }
            if let problem = onSend(ReviewComment.message(comments), pane) { complain(problem) } else { page.run("project.sent()") }
        } else if message["copy"] != nil {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ReviewComment.message(comments), forType: .string)
        } else if let root = repository?.root {
            Self.comments[root] = notes.isEmpty ? nil : notes
            hasComments = !comments.isEmpty
            showReviewers()
        }
    }

    private func showReviewers() {
        guard hasComments else { return }
        page.run("project.reviewers(list)", ["list": reviewers.map { ["pane": $0.pane, "name": $0.name] }])
    }

    private func complain(_ words: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Your comments weren’t sent"
        alert.informativeText = words
        alert.beginSheetModal(for: window)
    }

    // MARK: - PaneContent

    var title: String { ((repository?.root ?? folder) as NSString).lastPathComponent }
    var keyboardTarget: NSView { page.web }
    var workingDirectory: String? { folder }

    func shutDown() {
        work?.cancel()
        watcher = nil
        signIn?.invalidate()
        page.web.stopLoading()
    }

    func settle() {}

    func look(for text: String) {
        needle = text
        guard !text.isEmpty else { onSearch?(nil, 0); return }
        selectMatch(older: false)
    }

    func selectMatch(older: Bool) {
        page.web.find(needle, backwards: older) { [weak self] found in self?.onSearch?(nil, found ? -1 : 0) }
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
        let bar = BrowserView.barHeight, size = ChromeButton.size
        back.frame = NSRect(x: 8, y: (bar - size) / 2, width: size, height: size)
        let x = back.isHidden ? 8 : 12 + size
        tabs.frame = NSRect(x: x, y: (bar - size) / 2, width: max(0, bounds.width - x - 8), height: size)
        page.web.frame = NSRect(x: 0, y: bar, width: bounds.width, height: max(0, bounds.height - bar))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        layer?.backgroundColor = Theme.current.pane.cgColor
        page.web.underPageBackgroundColor = Theme.current.pane
    }

    private func refreshBar() {
        back.isHidden = !canGoBack
        if case let .tab(tab) = trail[0].screen { tabs.selected = Tab.allCases.firstIndex(of: tab)! }
        needsLayout = true
    }
}

/// A row of words, one of them chosen.
final class TabStrip: NSView {
    var onChoose: ((Int) -> Void)?
    var selected = 0 { didSet { if oldValue != selected { refresh() } } }
    private var items: [Item] = []

    init(_ names: [String]) {
        super.init(frame: .zero)
        items = names.enumerated().map { index, name in
            let item = Item(name)
            item.onClick = { [weak self] in self?.onChoose?(index) }
            addSubview(item)
            return item
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func refresh() {
        for (index, item) in items.enumerated() { item.isChosen = index == selected }
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for item in items {
            item.frame = NSRect(x: x, y: 0, width: item.width, height: bounds.height)
            x += item.width + 2
        }
    }

    private final class Item: NSView {
        private let name: String
        var onClick: (() -> Void)?
        var isChosen = false { didSet { needsDisplay = true; setAccessibilityValue(isChosen ? 1 : 0) } }
        private var isHovered = false { didSet { needsDisplay = true } }
        private static let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        let width: CGFloat

        init(_ name: String) {
            self.name = name
            width = ceil(NSAttributedString(string: name, attributes: [.font: Self.font]).size().width) + 18
            super.init(frame: .zero)
            setAccessibilityElement(true)
            setAccessibilityRole(.radioButton)
            setAccessibilityLabel(name)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func accessibilityPerformPress() -> Bool { onClick?(); return true }

        override func draw(_ dirtyRect: NSRect) {
            let theme = Theme.current
            if isChosen || isHovered {
                (isChosen ? theme.selected : theme.hover).setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
            }
            Chrome.text(name, in: bounds.insetBy(dx: 9, dy: 0), font: Self.font, color: isChosen ? theme.ink : theme.secondary)
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil
            ))
        }

        override func mouseEntered(with event: NSEvent) { isHovered = true }
        override func mouseExited(with event: NSEvent) { isHovered = false }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
        }
    }
}

/// Says when anything in these folders changes, however deep.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: () -> Void

    init?(_ paths: [String], _ onChange: @escaping () -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        stream = FSEventStreamCreate(
            nil, { _, info, _, _, _, _ in Unmanaged<FolderWatcher>.fromOpaque(info!).takeUnretainedValue().onChange() },
            &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)
        )
        guard let stream else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
