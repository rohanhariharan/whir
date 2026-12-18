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

/// The window: a rail on the left, the active session's panes on the right.
final class TabHost: NSView {
    let content = NSView()
    private let sidebar = SidebarView()
    private(set) var workspaces: [Workspace] = []
    private(set) var activeWorkspace = 0
    /// Commands running out of sight: see BackgroundTasks.
    var tasks: [BackgroundTask] = []
    private var sidebarVisible = true
    /// 1 with the rail open, 0 with it closed, and in between on the way.
    private var railProgress: CGFloat = 1
    private let railToggle = ChromeButton(symbol: "sidebar.left", label: "Toggle sidebar (⌘\\)")
    private var refreshTimer: Timer?
    private var bookmarks: [Bookmark] = [] {
        didSet {
            sidebar.bookmarks = bookmarks
            for panel in welcomes { panel.welcome?.model.bookmarks = bookmarks }
        }
    }

    private var sidebarWidth: CGFloat { (SidebarView.width * railProgress).rounded() }

    var current: Session? {
        guard workspaces.indices.contains(activeWorkspace) else { return nil }
        let workspace = workspaces[activeWorkspace]
        guard workspace.sessions.indices.contains(workspace.selected) else { return nil }
        return workspace.sessions[workspace.selected]
    }

    /// With `before`, as it was left, around shells that are still running.
    init(frame: NSRect, before: Layout? = nil, welcome: Bool = false) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.current.chrome.cgColor

        addSubview(sidebar)
        addSubview(content)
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
        sidebar.onOpenTask = { [weak self] id in
            guard let self, let task = self.tasks.first(where: { $0.panel.id == id }) else { return }
            self.open(task)
        }
        sidebar.onEndTask = { [weak self] id in
            guard let self, let task = self.tasks.first(where: { $0.panel.id == id }) else { return }
            self.end(task)
        }

        loadBookmarks()
        sidebar.onAddBookmark = { [weak self] command in
            self?.addBookmark(command)
        }
        sidebar.onRunBookmark = { [weak self] index in
            guard let self, self.bookmarks.indices.contains(index) else { return }
            self.run(self.bookmarks[index].command)
        }
        sidebar.onRemoveBookmark = { [weak self] index in
            guard let self, self.bookmarks.indices.contains(index) else { return }
            self.removeBookmark(self.bookmarks[index].command)
        }

        if let before { goBack(to: before) } else {
            workspaces = [Workspace(name: "whir")]
            if welcome { showWelcome() } else { addSession() }
        }

        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.updateTasks()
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
        // The rail holds the traffic lights. Without it they need a row above.
        let top = (bar + (gap - bar) * railProgress).rounded()
        content.frame = NSRect(
            x: left,
            y: top,
            width: max(0, bounds.width - left - gap),
            height: max(0, bounds.height - top - gap)
        )

        for workspace in workspaces {
            for session in workspace.sessions {
                session.frame = content.bounds
            }
        }
        for task in tasks { task.shelf?.frame = content.bounds }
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
        addSession(PanelView(first), to: workspace, show: show)
    }

    @discardableResult
    private func addSession(_ first: PanelView, to workspace: Int, show: Bool) -> Session {
        let session = Session(frame: content.bounds, panel: first)
        adopt(session)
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

    func adopt(_ session: Session) {
        session.putsAway = { [weak self] in self?.putAway($0) ?? false }
        session.onDetach = { [weak self, weak session] in
            if let session { self?.detach($0, from: session) }
        }
        session.isHidden = true
        session.onEmpty = { [weak self, weak session] in
            if let session { self?.close(session: session) }
        }
        session.onActivity = { [weak self, weak session] terminal, old, new in
            guard let self, let session else { return }
            self.activityChanged(in: session, terminal: terminal, old: old, new: new)
        }
        content.addSubview(session)
    }

    // MARK: - Coming back

    private func goBack(to before: Layout) {
        // Every old name is taken before anything new can be given one.
        let nodes = before.workspaces.flatMap(\.sessions).map(\.root) + (before.tasks ?? []).compactMap(\.node)
        for name in nodes.flatMap(\.names) { ShortID.take(name, "p") }
        // Shells want their size once, and they want the right one.
        layoutSubtreeIfNeeded()
        workspaces = before.workspaces.map { place in
            let workspace = Workspace(name: place.name, colorIndex: place.color)
            workspace.collapsed = place.collapsed
            workspace.selected = place.selected
            workspace.sessions = place.sessions.map { Session(frame: content.bounds, $0) }
            return workspace
        }
        activeWorkspace = before.active
        for saved in before.tasks ?? [] {
            let started = Date(timeIntervalSince1970: saved.started), ended = saved.ended.map(Date.init(timeIntervalSince1970:))
            let open = workspaces.flatMap(\.sessions).flatMap { $0.allPanels() }.first { $0.id == saved.pane }
            guard let panel = open ?? saved.node?.build() as? PanelView, panel.terminal != nil else { continue }
            let task = BackgroundTask(panel: panel, command: saved.command, name: saved.name, started: started, ended: ended)
            tasks.append(task)
            if open == nil { shelve(task) }
        }
        if workspaces.isEmpty {
            workspaces = [Workspace(name: "whir")]
            addSession()
        }
        for session in workspaces.flatMap(\.sessions) {
            adopt(session)
            session.layoutSubtreeIfNeeded()
        }
        show()
    }

    private var saved: Layout?

    /// Write down where everything is, if that has changed.
    func saveLayout() {
        guard Keeping.isOn, let window else { return }
        let frame = window.frame
        let now = Layout(
            workspaces: workspaces.map { workspace in
                let groups = workspace.sessions.map(\.arrangement)
                return Layout.Place(
                    name: workspace.name, color: workspace.colorIndex, collapsed: workspace.collapsed,
                    selected: groups.prefix(workspace.selected).compactMap { $0 }.count, sessions: groups.compactMap { $0 }
                )
            },
            active: activeWorkspace,
            tasks: tasks.compactMap { task in
                let node = Layout.Node(task.panel)
                return node == nil ? nil : Layout.Task(
                    pane: task.panel.id, node: task.shelf == nil ? nil : node, command: task.command, name: task.name,
                    started: task.started.timeIntervalSince1970, ended: task.ended?.timeIntervalSince1970
                )
            },
            window: [frame.minX, frame.minY, frame.width, frame.height].map(Double.init)
        )
        guard now != saved else { return }
        saved = now
        now.save()
    }

    var terminals: [TerminalView] {
        (workspaces.flatMap(\.sessions) + tasks.compactMap(\.shelf)).flatMap { $0.allPanels() }.compactMap(\.terminal)
    }

    /// Programs somebody might miss, each once, in the order they are seen.
    var runningPrograms: [String] {
        var names: [String] = []
        for terminal in terminals {
            // Only what has been there a moment: a prompt runs programs too.
            let front = terminal.editor?.program ?? terminal.session.foregroundProgram().flatMap { $0 == terminal.program ? $0 : nil }
            for name in [front].compactMap({ $0 }) + terminal.session.backgroundPrograms() where !names.contains(name) { names.append(name) }
        }
        return names
    }

    func endEverything() {
        refreshTimer?.invalidate()
        let all = workspaces.flatMap(\.sessions) + tasks.compactMap(\.shelf)
        // Nothing is put away now.
        tasks = []
        for session in all { session.tearDown() }
    }

    /// Give a panel a session of its own, and go there.
    func detach(_ panel: PanelView, from session: Session) {
        guard panel.split != nil, let place = place(of: session) else { return }
        session.remove(panel)
        addSession(panel, to: place.workspace, show: true)
        current?.settle()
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
        for task in tasks where task.panel.id == id { if let shelf = task.shelf { return (shelf, task.panel) } }
        return nil
    }

    /// Bring a panel on screen and give it the keyboard.
    func reveal(_ panel: PanelView, in session: Session) {
        guard let place = place(of: session) else {
            if let task = task(of: panel) { open(task) }
            return
        }
        session.focus(panel)
        select(workspace: place.workspace, session: place.session)
    }

    /// Go to the agent that most needs an answer: the next one after here that
    /// is waiting, going around.
    @discardableResult
    func revealWaiting() -> PanelView? {
        let all = (workspaces.flatMap(\.sessions) + tasks.compactMap(\.shelf)).flatMap { session in session.allPanels().map { (session, $0) } }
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

        // Nobody closes the welcome to leave: a terminal is what comes next.
        if workspaces.count == 1, workspace.sessions.count == 1, session.allPanels().allSatisfy({ $0.welcome != nil }) {
            Preferences.isWelcomed = true
            addSession()
        }

        session.tearDown()
        session.removeFromSuperview()
        workspace.sessions.remove(at: index)

        if workspace.sessions.isEmpty {
            if workspaces.count == 1 {
                if tasks.contains(where: { $0.ended == nil }) {
                    // Something goes on out of sight, so this asks about it. If
                    // it comes back, the answer was to stay.
                    NSApp.terminate(nil)
                    addSession()
                    return
                }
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

    // MARK: - Welcome

    private var welcomes: [PanelView] {
        workspaces.flatMap(\.sessions).flatMap { $0.allPanels() }.filter { $0.welcome != nil }
    }

    /// The same one again if it is still open.
    func showWelcome() {
        if let open = welcomes.first, let place = find(pane: open.id) {
            if let index = self.place(of: place.session) { select(workspace: index.workspace, session: index.session) }
            return place.session.focus(open)
        }
        let view = WelcomeView(), model = view.model
        let session = addSession(view, to: activeWorkspace, show: true)
        guard let id = session.allPanels().first?.id else { return }
        model.bookmarks = bookmarks
        model.addBookmark = { [weak self] in self?.addBookmark($0) }
        model.removeBookmark = { [weak self] in self?.removeBookmark($0) }
        model.openPane = { [weak self] last in
            guard let place = self?.find(pane: id) else { return nil }
            let terminal = TerminalView(directory: nil)
            // Agents share one side, so this page keeps its own.
            if let last, place.session.allPanels().contains(where: { $0 === last }) {
                return place.session.split(last, axis: .vertical, content: terminal)
            }
            let room = place.session.room(beside: place.panel)
            return place.session.split(room.panel, axis: room.axis, content: terminal)
        }
        model.showPane = { [weak self] panel in self?.find(pane: panel.id)?.session.focus(panel) }
        model.finish = { [weak self] in
            if let place = self?.find(pane: id) { place.session.close(place.panel) }
        }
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
        saveBookmarks()
    }

    private func removeBookmark(_ command: String) {
        bookmarks.removeAll { $0.command == command }
        saveBookmarks()
    }

    /// In the terminal you are in, or one beside whatever else that is.
    private func run(_ command: String) {
        guard let session = current, let panel = session.focused else { return }
        if let terminal = panel.terminal { return terminal.session.write(command + "\r") }
        let terminal = TerminalView(directory: panel.content.workingDirectory)
        let room = session.room(beside: panel)
        session.split(room.panel, axis: room.axis, content: terminal)
        terminal.run(command)
    }

    private func saveBookmarks() {
        if let data = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(data, forKey: "whir.bookmarks")
        }
    }

    // MARK: - Rail contents

    func refresh() {
        sidebar.workspaces = workspaces.map { workspace in
            WorkspaceInfo(
                name: workspace.name,
                colorIndex: workspace.colorIndex,
                collapsed: workspace.collapsed,
                sessions: workspace.sessions.map { session in
                    // An idle shell is named by its folder already.
                    let panel = session.focused
                    let program = panel?.terminal.map { $0.editor?.program ?? $0.program } ?? panel?.heading.program
                    let folder = panel?.terminal?.session.workingDirectory().map { (($0 as NSString).abbreviatingWithTildeInPath as NSString).lastPathComponent }
                    return TabInfo(
                        title: panel?.content.title ?? "",
                        detail: program == nil ? "" : folder ?? "",
                        program: program,
                        activity: session.activity
                    )
                },
                selected: workspace.selected
            )
        }
        sidebar.activeWorkspace = activeWorkspace
        sidebar.tasks = tasks.map { TaskInfo(id: $0.panel.id, title: $0.title, command: $0.command, time: $0.time, state: $0.state) }
        sidebar.newVersion = MainActor.assumeIsolated { Updates.shared.available }

        // With the rail closed nothing else on screen says an agent is stuck.
        let others = workspaces.flatMap(\.sessions).filter { $0 !== current } + tasks.compactMap(\.shelf)
        let waiting = others.contains { $0.activity?.state == .blocked }
        railToggle.highlighted = !sidebarVisible && waiting

        for panel in current?.allPanels() ?? [] { panel.refreshHeading() }
        noteConversations()
        saveLayout()
    }

    private var conversationsNoted = Date.distantPast

    /// Which conversation each agent has open, so a restart can bring it back.
    /// Every few seconds: it means reading other programs' files.
    private func noteConversations() {
        guard Keeping.isOn, Date().timeIntervalSince(conversationsNoted) > 3 else { return }
        conversationsNoted = Date()
        var taken = Set<String>()
        for terminal in terminals {
            guard let pid = terminal.session.foregroundID(), let name = Processes.name(of: pid), Conversation.agents.contains(name) else {
                terminal.conversation = nil
                continue
            }
            terminal.conversation = Conversation.of(pid, named: name, taken: taken)
            if let id = terminal.conversation?.id { taken.insert(id) }
        }
    }

    var dumpFrames: String {
        var out = "rail=\(sidebarWidth) sidebar=\(sidebar.frame) sessions=\(workspaces.map { $0.sessions.count })\n"
        out += "content=\(content.frame)\n"
        for panel in current?.allPanels() ?? [] {
            out += "panel=\(panel.convert(panel.bounds, to: self)) focused=\(panel.isFocused) hidden=\(panel.isHiddenOrHasHiddenAncestor) \(panel.header.heading)\n"
        }
        return out
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
