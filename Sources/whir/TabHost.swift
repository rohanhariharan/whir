import AppKit

/// A workspace is a named group of sessions. The rail shows them as sections;
/// the window shows one session at a time.
final class Workspace {
    /// What commands call this workspace.
    let id = ShortID.next("w")
    var name: String
    var colorIndex: Int
    var collapsed: Bool
    var sessions: [Session]
    var selected: Int

    init(name: String, colorIndex: Int = 0) {
        self.name = name
        self.colorIndex = colorIndex
        self.collapsed = false
        self.sessions = []
        self.selected = 0
    }
}

/// The line above the panes: what you are looking at and where it is running.
final class PaneHeaderView: NSView {
    var title = "" {
        didSet { if oldValue != title { needsDisplay = true } }
    }
    var detail = "" {
        didSet { if oldValue != detail { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    /// It is part of the title bar, so the pointer drags the window through it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current
        let used = Chrome.text(
            title, in: bounds, font: .systemFont(ofSize: 13, weight: .medium), color: theme.ink
        )
        let x = used + 8
        guard !detail.isEmpty, bounds.width - x > 40 else { return }
        Chrome.text(
            detail,
            in: NSRect(x: x, y: 0, width: bounds.width - x, height: bounds.height),
            font: .systemFont(ofSize: 13), color: theme.tertiary
        )
    }
}

/// The window: a rail on the left, the active session's panes on the right.
final class TabHost: NSView {
    private let content = NSView()
    private let sidebar = SidebarView()
    private let paneHeader = PaneHeaderView()
    private(set) var workspaces: [Workspace] = []
    private(set) var activeWorkspace = 0
    private var sidebarVisible = true
    /// 1 with the rail open, 0 with it closed, and in between on the way.
    private var railProgress: CGFloat = 1
    private let railToggle = ChromeButton(symbol: "sidebar.left", label: "Toggle sidebar (⌘\\)")
    private var refreshTimer: Timer?
    private var bookmarks: [Bookmark] = []

    private var sidebarWidth: CGFloat { (SidebarView.width * railProgress).rounded() }

    var current: Session? {
        guard workspaces.indices.contains(activeWorkspace) else { return nil }
        let workspace = workspaces[activeWorkspace]
        guard workspace.sessions.indices.contains(workspace.selected) else { return nil }
        return workspace.sessions[workspace.selected]
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.current.chrome.cgColor

        addSubview(sidebar)
        addSubview(content)
        addSubview(paneHeader)
        addSubview(railToggle)
        railToggle.onClick = { [weak self] in self?.toggleSidebar() }

        sidebar.onSelectSession = { [weak self] workspace, session in
            self?.select(workspace: workspace, session: session)
        }
        sidebar.onNewSession = { [weak self] in self?.addSession() }
        sidebar.onNewWorkspace = { [weak self] in self?.addWorkspace() }
        sidebar.onRename = { [weak self] index, name in
            guard let self, self.workspaces.indices.contains(index) else { return }
            self.workspaces[index].name = name
            self.refresh()
        }
        sidebar.onHeaderClick = { [weak self] index in
            guard let self, self.workspaces.indices.contains(index) else { return }
            self.workspaces[index].collapsed.toggle()
            if !self.workspaces[index].collapsed, index != self.activeWorkspace {
                self.activateWorkspace(index)
            }
            self.refresh()
        }
        sidebar.onEndEditing = { [weak self] in
            if let session = self?.current, let panel = session.focused { session.focus(panel) }
        }
        sidebar.onColor = { [weak self] index, colour in
            guard let self, self.workspaces.indices.contains(index) else { return }
            self.workspaces[index].colorIndex = colour
            self.refresh()
        }

        sidebar.onOpenProject = { [weak self] in self?.openProject() }

        loadBookmarks()
        sidebar.bookmarks = bookmarks
        sidebar.onAddBookmark = { [weak self] command in
            self?.addBookmark(command)
        }
        sidebar.onRunBookmark = { [weak self] index in
            guard let self, self.bookmarks.indices.contains(index) else { return }
            let command = self.bookmarks[index].command
            guard let terminal = self.current?.focused?.terminal else { return }
            terminal.session.write(command + "\r")
        }

        let workspace = Workspace(name: "whir")
        workspaces = [workspace]
        addSession()

        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        refreshTimer?.invalidate()
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let rail = sidebarWidth
        let bar = Chrome.barHeight
        let gap: CGFloat = 8

        // The rail slides rather than squeezes, so its rows never reflow.
        sidebar.frame = NSRect(
            x: rail - SidebarView.width, y: 0, width: SidebarView.width, height: bounds.height
        )
        sidebar.isHidden = railProgress == 0

        // The toggle stays beside the traffic lights whether the rail is open
        // or closed, so the same spot always undoes what it just did.
        let size = ChromeButton.size
        railToggle.frame = NSRect(x: 80, y: (bar - size) / 2, width: size, height: size)

        // With the rail open its own edge is the gap; closed, the panes need one.
        let left = max(gap, rail)
        content.frame = NSRect(
            x: left,
            y: bar,
            width: max(0, bounds.width - left - gap),
            height: max(0, bounds.height - bar - gap)
        )

        let titleX = max(left + 6, railToggle.frame.maxX + 10)
        paneHeader.frame = NSRect(x: titleX, y: 0, width: max(0, bounds.width - titleX - 16), height: bar)

        for workspace in workspaces {
            for session in workspace.sessions {
                session.frame = content.bounds
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = Theme.current.chrome.cgColor
    }

    // MARK: - Sessions

    /// A new session starts where you are. A new workspace starts at home.
    @discardableResult
    func addSession() -> Session? {
        guard workspaces.indices.contains(activeWorkspace) else { return nil }
        return addSession(
            TerminalView(directory: current?.focused?.content.workingDirectory), to: activeWorkspace, show: true
        )
    }

    /// Without `show` it opens in the background and you keep your place.
    @discardableResult
    func addSession(_ first: PaneContent, to workspace: Int, show: Bool) -> Session {
        let session = Session(frame: content.bounds, content: first)
        session.isHidden = true
        session.onEmpty = { [weak self, weak session] in
            if let session { self?.close(session: session) }
        }
        session.onActivity = { [weak self, weak session] terminal, old, new in
            guard let self, let session else { return }
            self.activityChanged(in: session, terminal: terminal, old: old, new: new)
        }
        content.addSubview(session)

        workspaces[workspace].sessions.append(session)
        if show {
            select(workspace: workspace, session: workspaces[workspace].sessions.count - 1)
        } else {
            // Nothing draws a hidden view, but its shell still needs a size.
            session.layoutSubtreeIfNeeded()
            refresh()
        }
        return session
    }

    func openProject() {
        guard let session = current, let panel = session.focused else { return }
        session.openProject(beside: panel)
    }

    func addWorkspace() {
        let workspace = appendWorkspace(named: nil)
        addSession(TerminalView(directory: nil), to: workspace, show: true)
    }

    /// An empty workspace, for a session to go straight into.
    func appendWorkspace(named name: String?) -> Int {
        workspaces.append(Workspace(name: name ?? "Workspace \(workspaces.count + 1)"))
        return workspaces.count - 1
    }

    // MARK: - Finding things by name

    func place(of session: Session) -> (workspace: Int, session: Int)? {
        for (w, workspace) in workspaces.enumerated() {
            if let s = workspace.sessions.firstIndex(where: { $0 === session }) { return (w, s) }
        }
        return nil
    }

    func find(pane id: String) -> (session: Session, panel: PanelView)? {
        for session in workspaces.flatMap(\.sessions) {
            if let panel = session.allPanels().first(where: { $0.id == id }) { return (session, panel) }
        }
        return nil
    }

    /// Bring a panel on screen and give it the keyboard.
    func reveal(_ panel: PanelView, in session: Session) {
        guard let place = place(of: session) else { return }
        session.focus(panel)
        select(workspace: place.workspace, session: place.session)
    }

    /// Go to the agent that most needs an answer: the next one after here that
    /// is waiting, going around.
    @discardableResult
    func revealWaiting() -> PanelView? {
        let all = workspaces.flatMap(\.sessions).flatMap { session in session.allPanels().map { (session, $0) } }
        let here = all.firstIndex { $0.1 === current?.focused } ?? 0
        for step in 1...max(1, all.count) {
            let (session, panel) = all[(here + step) % all.count]
            guard panel.terminal?.activity?.state == .blocked else { continue }
            reveal(panel, in: session)
            return panel
        }
        return nil
    }

    func select(workspace: Int, session: Int) {
        guard workspaces.indices.contains(workspace) else { return }
        let target = workspaces[workspace]
        guard target.sessions.indices.contains(session) else { return }

        activeWorkspace = workspace
        workspaces[workspace].selected = session
        show()
    }

    private func activateWorkspace(_ index: Int) {
        guard workspaces.indices.contains(index) else { return }
        let workspace = workspaces[index]
        activeWorkspace = index
        if workspace.sessions.isEmpty {
            addSession()
        } else {
            workspaces[index].selected = min(workspace.selected, workspace.sessions.count - 1)
            show()
        }
    }

    private func show() {
        for (workspaceIndex, workspace) in workspaces.enumerated() {
            for (sessionIndex, session) in workspace.sessions.enumerated() {
                session.isHidden = !(workspaceIndex == activeWorkspace && sessionIndex == workspace.selected)
            }
        }
        refresh()
        if let session = current, let panel = session.focused ?? session.allPanels().first {
            session.focus(panel)
        }
        markSeenIfVisible()
    }

    // MARK: - Agent status

    private func activityChanged(
        in session: Session, terminal: TerminalView, old: AgentActivity?, new: AgentActivity?
    ) {
        if let new, new.state != old?.state, let event = AgentEvent(new.state), !terminal.hasKeyboard {
            // Wait a moment first: an agent that answers its own question, or
            // starts the next step straight away, did not need you.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak terminal] in
                guard let terminal, !terminal.hasKeyboard else { return }
                // Gone because it was seen still counts; moved on does not.
                let now = terminal.activity?.state
                if now == new.state || (now == nil && new.state.waitsToBeSeen) { Sounds.shared.play(event) }
            }
        }
        // This arrives while the terminal is still parsing, so react after it.
        DispatchQueue.main.async { [weak self] in
            self?.markSeenIfVisible()
            self?.refresh()
        }
    }

    /// The session on screen in the front window has been seen.
    private func markSeenIfVisible() {
        if window?.isKeyWindow == true { current?.markSeen() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowBecameKey),
                name: NSWindow.didBecomeKeyNotification, object: window
            )
        }
    }

    @objc private func windowBecameKey(_ notification: Notification) { markSeenIfVisible() }

    func selectNext() {
        guard let workspace = workspaces[safe: activeWorkspace], workspace.sessions.count > 1 else { return }
        select(workspace: activeWorkspace, session: (workspace.selected + 1) % workspace.sessions.count)
    }

    func closeCurrentSession() {
        if let current { close(session: current) }
    }

    /// Close one session by identity: a shell can exit in a session that is not
    /// the one on screen.
    func close(session: Session) {
        guard
            let workspaceIndex = workspaces.firstIndex(where: { $0.sessions.contains { $0 === session } }),
            let index = workspaces[workspaceIndex].sessions.firstIndex(where: { $0 === session })
        else { return }
        let workspace = workspaces[workspaceIndex]

        session.tearDown()
        session.removeFromSuperview()
        workspace.sessions.remove(at: index)

        if workspace.sessions.isEmpty {
            if workspaces.count == 1 {
                window?.close()
                return
            }
            workspaces.remove(at: workspaceIndex)
            if workspaceIndex < activeWorkspace || activeWorkspace == workspaces.count {
                activeWorkspace -= 1
            }
        } else if index < workspace.selected || workspace.selected == workspace.sessions.count {
            workspace.selected -= 1
        }
        show()
    }

    func toggleSidebar() {
        sidebarVisible.toggle()
        let from = railProgress
        let to: CGFloat = sidebarVisible ? 1 : 0
        Animator.run(duration: 0.26, { [weak self] t in
            guard let self else { return }
            self.railProgress = from + (to - from) * t
            self.needsLayout = true
            self.layoutSubtreeIfNeeded()
        }, completion: { [weak self] in
            self?.current?.settle()
        })
    }

    // MARK: - Bookmarks

    private func loadBookmarks() {
        guard let data = UserDefaults.standard.data(forKey: "whir.bookmarks"),
              let decoded = try? JSONDecoder().decode([Bookmark].self, from: data)
        else { return }
        bookmarks = decoded
    }

    private func addBookmark(_ command: String) {
        let name = command.split(separator: " ").first.map(String.init) ?? command
        bookmarks.append(Bookmark(name: name, command: command))
        sidebar.bookmarks = bookmarks
        if let data = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(data, forKey: "whir.bookmarks")
        }
    }

    // MARK: - Rail contents

    private func refresh() {
        sidebar.workspaces = workspaces.map { workspace in
            WorkspaceInfo(
                name: workspace.name,
                colorIndex: workspace.colorIndex,
                collapsed: workspace.collapsed,
                sessions: workspace.sessions.map { session in
                    let label = Self.label(for: session)
                    return TabInfo(
                        title: label.title,
                        detail: label.program == nil ? "" : label.folder,
                        program: label.program,
                        activity: session.activity
                    )
                },
                selected: workspace.selected
            )
        }
        sidebar.activeWorkspace = activeWorkspace

        // With the rail closed nothing else on screen says an agent is stuck.
        let waiting = workspaces.contains { $0.sessions.contains { $0 !== current && $0.activity?.state == .blocked } }
        railToggle.highlighted = !sidebarVisible && waiting

        if let current {
            let label = Self.label(for: current)
            paneHeader.title = label.title
            paneHeader.detail = label.path == label.title ? "" : label.path
        }
    }

    /// What to call a session. A running program is its name; an idle shell is
    /// the folder it sits in, because a rail of rows all reading "zsh" tells
    /// you nothing.
    private static func label(
        for session: Session
    ) -> (title: String, folder: String, path: String, program: String?) {
        let panel = session.focused ?? session.allPanels().first
        if let browser = panel?.browser { return (browser.title, "", browser.address, "browser") }
        if let project = panel?.project {
            let path = project.repository?.root ?? project.folder
            return (project.title, "", (path as NSString).abbreviatingWithTildeInPath, "project")
        }
        if let reader = panel?.reader {
            return (reader.title, "", (reader.file.path as NSString).abbreviatingWithTildeInPath, "document")
        }
        guard let terminal = panel?.terminal else { return ("", "", "", nil) }
        let path = terminal.session.workingDirectory()
            .map { ($0 as NSString).abbreviatingWithTildeInPath } ?? ""
        return (terminal.title, (path as NSString).lastPathComponent, path, terminal.program)
    }

    var dumpFrames: String {
        var out = "rail=\(sidebarWidth) sidebar=\(sidebar.frame) sessions=\(workspaces.map { $0.sessions.count })\n"
        out += "content=\(content.frame)\n"
        for panel in current?.allPanels() ?? [] {
            out += "panel=\(panel.convert(panel.bounds, to: self)) focused=\(panel.isFocused)\n"
        }
        return out
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
