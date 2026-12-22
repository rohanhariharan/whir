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
    /// Shells to open a session with, from the + button.
    private lazy var shellsMenu = ShellsMenu { [weak self] in self }
    let content = NSView()
    private let sidebar = SidebarView()
    /// In place of the panes while there are none.
    private let start = StartView()
    private(set) var workspaces: [Workspace] = []
    private(set) var activeWorkspace = 0
    /// Commands running out of sight: see BackgroundTasks.
    var tasks: [BackgroundTask] = []
    /// Endings whose tasks made way before `jet wait --any` could tell.
    var untold: [(starter: String, ending: BackgroundTask.Ending)] = []
    private var sidebarVisible = true
    /// When each pane's programs last asked for a notification, so one can't
    /// send a stream of them.
    private var lastNotes: [String: Date] = [:]
    /// 1 with the rail open, 0 with it closed, and in between on the way.
    private var railProgress: CGFloat = 1
    private let railToggle = ChromeButton(symbol: "sidebar.left", label: "Toggle sidebar (⌘\\)")
    private var refreshTimer: Timer?
    private var bookmarks: [Bookmark] = [] {
        didSet {
            sidebar.bookmarks = bookmarks
            start.hasBookmarks = !bookmarks.isEmpty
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

        addSubview(sidebar)
        addSubview(content)
        start.isHidden = true
        start.onNewTab = { [weak self] in self?.addSession() }
        start.onReopen = { [weak self] in self?.reopenClosed() }
        addSubview(start)
        addSubview(railToggle)
        railToggle.onClick = { [weak self] in self?.toggleSidebar() }

        sidebar.onSelectSession = { [weak self] workspace, session in
            guard let self, let chosen = self.workspaces[safe: workspace]?.sessions[safe: session] else { return }
            // Going to a session lists its panes; pressing it again, once you
            // are there, puts them away or brings them back.
            chosen.isExpanded = chosen.allPanels().count > 1 && (chosen !== self.current || !chosen.isExpanded)
            self.select(workspace: workspace, session: session)
        }
        sidebar.onSelectPane = { [weak self] id in self?.revealAgent(id) }
        sidebar.onNewSession = { [weak self] in self?.addSession() }
        sidebar.newSessionMenu = { [weak self] in self?.shellsMenu.menu }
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
            guard let self else { return }
            if let session = self.current, let panel = session.focused { session.focus(panel) } else { self.window?.makeFirstResponder(self.start) }
        }
        sidebar.onColor = { [weak self] index, colour in
            guard let self, self.workspaces.indices.contains(index) else { return }
            self.workspaces[index].colorIndex = colour
            self.refresh()
        }

        sidebar.onOpenRemote = { [weak self] in self?.chooseComputer() }
        sidebar.onOpenProject = { [weak self] in self?.openProject() }
        sidebar.onSelectAgent = { [weak self] id in self?.revealAgent(id) }
        sidebar.onSelectScreen = { [weak self] name in self?.showScreen(name) }
        sidebar.onStopScreen = { [weak self] name in
            GBoxCommand.shutDown(name)
            self?.refresh()
        }
        sidebar.onSelectBox = { [weak self] name in self?.connect(to: Boxes.host(name)) }
        sidebar.onStopBox = { [weak self] name in
            // It takes a moment to stop, so not on the main thread.
            DispatchQueue.global(qos: .userInitiated).async {
                Boxes.stop(name)
                DispatchQueue.main.async { self?.refresh() }
            }
        }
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
            workspaces = [Workspace(name: "jet")]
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
        // Full screen has no traffic lights to sit beside.
        let fullScreen = window?.styleMask.contains(.fullScreen) == true
        railToggle.frame = NSRect(x: fullScreen ? 10 : 80, y: (bar - size) / 2, width: size, height: size)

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
        start.frame = content.frame
        start.bookmarksY = railProgress == 1 ? sidebar.bookmarksY - top : nil

        for workspace in workspaces {
            for session in workspace.sessions {
                session.frame = content.bounds
            }
        }
        for task in tasks { task.shelf?.frame = content.bounds }
    }

    // MARK: - Sessions

    /// A new session starts where you are. A new workspace starts at home.
    /// `shell` is a path; without one it runs the shell chosen in Settings.
    @discardableResult
    func addSession(shell: String? = nil) -> Session? {
        guard workspaces.indices.contains(activeWorkspace) else { return nil }
        return addSession(
            TerminalView(directory: current?.focused?.content.workingDirectory, shellPath: shell), to: activeWorkspace, show: true
        )
    }

    /// Without `show` it opens in the background and you keep your place.
    @discardableResult
    func addSession(_ first: PaneContent, to workspace: Int, show: Bool) -> Session {
        addSession(PanelView(first), to: workspace, show: show)
    }

    @discardableResult
    func addSession(_ first: PanelView, to workspace: Int, show: Bool) -> Session {
        let session = Session(frame: content.bounds, panel: first)
        // With every pane closed there is no place to keep.
        let show = show || current == nil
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
        session.onEmpty = { [weak self, weak session] byHand in
            if let session { self?.close(session: session, byHand: byHand) }
        }
        session.askBeforeClosing = { [weak self] panels, then in
            guard let self else { return then() }
            self.askToClose(panels, then: then)
        }
        session.onClosed = { [weak self] panel, beside, axis, first, ratio in
            guard let self, let kept = self.remember([panel], as: { Layout.Node(panel) }) else { return }
            self.keepClosed(Closed(node: kept.0, earlier: kept.1, place: .beside(beside, axis, first: first, ratio: ratio)))
        }
        session.onActivity = { [weak self, weak session] terminal, old, new in
            guard let self, let session else { return }
            self.activityChanged(in: session, terminal: terminal, old: old, new: new)
        }
        session.onNotification = { [weak self, weak session] terminal, title, body in
            guard let self, let session else { return }
            self.notify(for: terminal, in: session, title: title, body: body)
        }
        session.onLongCommand = { [weak self] in self?.notify(of: $0, from: $1) }
        session.onSendComments = { [weak self] text, pane in
            guard let self else { return "That agent isn’t here any more." }
            return self.send(text, toAgentIn: pane)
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
            (task.log, task.starter) = (saved.log, saved.starter)
            (task.isReported, task.notifies) = (saved.isReported ?? false, saved.notifies ?? false)
            tasks.append(task)
            if open == nil { shelve(task) }
        }
        if workspaces.isEmpty {
            workspaces = [Workspace(name: "jet")]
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
                    started: task.started.timeIntervalSince1970, ended: task.ended?.timeIntervalSince1970,
                    log: task.log, starter: task.starter, isReported: task.isReported, notifies: task.notifies
                )
            },
            window: [frame.minX, frame.minY, frame.width, frame.height].map(Double.init)
        )
        guard now != saved else { return }
        saved = now
        now.save()
    }

    var terminals: [TerminalView] {
        (workspaces.flatMap(\.sessions) + tasks.compactMap(\.shelf) + [dropped].compactMap { $0 }).flatMap { $0.allPanels() }.compactMap(\.terminal)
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
        let all = workspaces.flatMap(\.sessions) + tasks.compactMap(\.shelf) + [dropped].compactMap { $0 }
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
        guard let session = front, let panel = session.focused else { return }
        // Its files are on another computer, and are read from there.
        guard panel.terminal?.host == nil else {
            session.openProject(beside: panel)
            return
        }
        let folder = panel.content.workingDirectory ?? ""
        // In a worktree, everything the agent there has done; one that is open
        // already stays as it was left.
        guard Checkout.of(folder)?.isLinked == true, !session.allPanels().contains(where: { $0.project?.contains(folder) == true }) else {
            session.openProject(beside: panel)
            return
        }
        Task { @MainActor in
            let trees = try? await Worktrees.find(in: folder)
            let tree = try? await trees?.tree(trees?.here ?? folder)
            session.openProject(beside: panel, changesSince: tree.flatMap { $0.isOurs && !$0.base.isEmpty ? .some($0.base) : nil })
        }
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
        if let dropped, let panel = dropped.allPanels().first(where: { $0.id == id }) { return (dropped, panel) }
        for task in tasks where task.panel.id == id { if let shelf = task.shelf { return (shelf, task.panel) } }
        return nil
    }

    /// Bring a panel on screen and give it the keyboard.
    func reveal(_ panel: PanelView, in session: Session) {
        guard let place = place(of: session) else {
            if session === dropped { DropDown.shared.show(); session.focus(panel); return }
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
        guard !all.isEmpty else { return nil }
        let here = all.firstIndex { $0.1 === current?.focused } ?? 0
        for step in 1...max(1, all.count) {
            let (session, panel) = all[(here + step) % all.count]
            guard panel.terminal?.activity?.state == .blocked else { continue }
            reveal(panel, in: session)
            return panel
        }
        return nil
    }

    /// Go to the pane an agent runs in.
    func revealAgent(_ id: String) {
        let sessions = workspaces.flatMap(\.sessions) + tasks.compactMap(\.shelf)
        for session in sessions {
            if let panel = session.allPanels().first(where: { $0.id == id }) { return reveal(panel, in: session) }
        }
    }

    /// Open the list of agents, bringing the sidebar back first if it is away.
    func showAgents() {
        guard !sidebarVisible else { return sidebar.toggleAgents() }
        toggleSidebar()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.sidebar.toggleAgents() }
    }

    /// Every agent in the window: a program that reports its state, or a
    /// coding agent Jet knows.
    var agents: [AgentInfo] {
        let sessions = workspaces.flatMap(\.sessions) + tasks.compactMap(\.shelf)
        return sessions.flatMap { $0.allPanels() }.compactMap { panel -> AgentInfo? in
            guard let terminal = panel.terminal, let program = terminal.program else { return nil }
            let known = CodingAgent.known.first { $0.command == program }
            guard known != nil || terminal.isReporting else { return nil }
            let path = terminal.session.workingDirectory()
            var place = path.map { (($0 as NSString).abbreviatingWithTildeInPath as NSString).lastPathComponent } ?? ""
            if let checkout = path.flatMap(Checkout.of) {
                // A worktree's folder is named after its branch, so say whose.
                if checkout.isLinked { place = checkout.project }
                if !checkout.branch.isEmpty { place += " · " + checkout.branch }
            }
            return AgentInfo(
                id: panel.id, program: program, name: known?.name ?? terminal.host?.shown ?? program, folder: place,
                activity: terminal.activity, since: terminal.activitySince
            )
        }.sorted(by: AgentInfo.order)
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
        start.isHidden = current != nil
        start.canReopen = canReopen
        if let session = current, let panel = session.focused ?? session.allPanels().first {
            session.focus(panel)
        } else {
            window?.makeFirstResponder(start)
        }
        markSeenIfVisible()
    }

    // MARK: - Command palette

    private var palette: CommandPalette?

    /// Open the palette over the window, or close it if it is open.
    func togglePalette() {
        present(CommandPalette(items: paletteItems()), as: .commands)
    }

    enum PaletteKind { case commands, search, computers }
    private var paletteKind = PaletteKind.commands

    /// Asked for again it closes; the other kind takes its place.
    func present(_ palette: CommandPalette, as kind: PaletteKind) {
        if self.palette != nil {
            closePalette()
            if paletteKind == kind { return }
        }
        paletteKind = kind
        palette.frame = bounds
        palette.autoresizingMask = [.width, .height]
        palette.onClose = { [weak self] in self?.closePalette() }
        addSubview(palette)
        self.palette = palette
        palette.layoutSubtreeIfNeeded()
        palette.focus()
    }

    private func closePalette() {
        guard let palette else { return }
        palette.removeFromSuperview()
        self.palette = nil
        if let session = current, let panel = session.focused { session.focus(panel) } else { window?.makeFirstResponder(start) }
    }

    /// Everything it can do: go to a pane, run a saved command, choose
    /// anything from the menus, open a page of Settings, or change theme.
    private func paletteItems() -> [PaletteItem] {
        var items: [PaletteItem] = []
        let here = current?.focused
        for workspace in workspaces {
            for session in workspace.sessions {
                for panel in session.allPanels() where panel !== here {
                    let terminal = panel.terminal
                    let program = terminal.map { $0.editor?.program ?? $0.program ?? $0.session.shellName } ?? panel.heading.program
                    let folder = panel.content.workingDirectory.map { (($0 as NSString).abbreviatingWithTildeInPath as NSString).lastPathComponent } ?? ""
                    let title = panel.content.title.isEmpty ? folder : panel.content.title
                    items.append(PaletteItem(
                        title: title, detail: [workspace.name, folder == title ? "" : folder].filter { !$0.isEmpty }.joined(separator: " · "),
                        program: program, symbol: program == nil ? "rectangle" : nil,
                        action: { [weak self, weak session, weak panel] in
                            if let session, let panel { self?.reveal(panel, in: session) }
                        }
                    ))
                }
            }
        }
        for bookmark in bookmarks {
            items.append(PaletteItem(title: bookmark.command, detail: current == nil ? "Run in a new session" : "Type in this pane", program: bookmark.program) { [weak self] in
                self?.run(bookmark.command)
            })
        }
        for host in RemoteHost.known() {
            items.append(PaletteItem(title: "Connect to \(host.name)", detail: host.place, symbol: "network") { [weak self] in self?.connect(to: RemoteHost(name: host.name)) })
        }
        for choice in ShellsMenu.choices {
            items.append(PaletteItem(title: "New Session with \(choice.title)", symbol: "terminal") { [weak self] in self?.addSession(shell: choice.path) })
        }
        for layout in SavedLayout.all {
            items.append(PaletteItem(title: "Open Layout: \(layout.name)", symbol: "rectangle.split.2x1") { [weak self] in self?.open(layout) })
        }
        func walk(_ menu: NSMenu, _ path: String) {
            for item in menu.items where !item.isSeparatorItem && !item.isHidden {
                if item.submenu?.delegate is LayoutsMenu || item.submenu?.delegate is ShellsMenu { continue }
                if let sub = item.submenu { walk(sub, menu === NSApp.mainMenu ? sub.title : path); continue }
                guard let action = item.action, action != #selector(AppDelegate.showPalette(_:)), action != #selector(AppDelegate.goToSession(_:)) else { continue }
                if let validator = item.target as? NSMenuItemValidation, !validator.validateMenuItem(item) { continue }
                let title = item.title.trimmingCharacters(in: CharacterSet(charactersIn: "…"))
                items.append(PaletteItem(title: title, detail: path, symbol: "command", shortcut: item.shortcutText) { [weak item] in
                    guard let item else { return }
                    NSApp.sendAction(action, to: item.target, from: item)
                })
            }
        }
        if let menu = NSApp.mainMenu { walk(menu, "") }
        for page in SettingsPage.allCases {
            items.append(PaletteItem(title: "Settings: \(page.rawValue)", symbol: "gearshape") {
                SettingsWindow.shared.show(page: page)
            })
        }
        for scheme in ColorScheme.all where scheme.id != Preferences.colorScheme {
            items.append(PaletteItem(title: "Theme: \(scheme.name)", symbol: "paintpalette") {
                Preferences.colorScheme = scheme.id
            })
        }
        return items
    }

    // MARK: - Undo close

    /// A pane or session that was closed by hand, to bring back.
    struct Closed {
        enum Place {
            /// Split from this pane, the way it was.
            case beside(String, SplitNodeView.Axis, first: Bool, ratio: CGFloat)
            /// A session of its own, in this workspace at this place.
            case session(String, Int)
        }
        var node: Layout.Node
        var earlier: [String: [UInt8]]
        var place: Place
    }

    private var closed: [Closed] = []
    private static let closedKept = 10

    private func keepClosed(_ item: Closed) {
        closed.append(item)
        if closed.count > Self.closedKept { closed.removeFirst() }
    }

    var canReopen: Bool { !closed.isEmpty }

    /// What these panels were, read while their programs still run: where
    /// each agent's conversation is, and what each screen showed.
    private func remember(_ panels: [PanelView], as node: () -> Layout.Node?) -> (Layout.Node, [String: [UInt8]])? {
        var taken = Set(terminals.compactMap { terminal in panels.contains { $0.terminal === terminal } ? nil : terminal.conversation?.id })
        var earlier: [String: [UInt8]] = [:]
        for panel in panels {
            guard let terminal = panel.terminal else { continue }
            if let pid = terminal.session.foregroundID(), let name = Processes.name(of: pid), Conversation.agents.contains(name) {
                terminal.conversation = Conversation.of(pid, named: name, taken: taken)
                if let id = terminal.conversation?.id { taken.insert(id) }
            }
            // With the modes the program set undone, so the new shell starts
            // on a clean line under it.
            if let shown = terminal.ghostty?.mainScreen(), !shown.isEmpty {
                earlier[panel.id] = shown + Array("\u{1b}[!p\r\n".utf8)
            }
        }
        return node().map { ($0.restarting, earlier) }
    }

    /// Bring back the last pane or session closed, in its place: the same
    /// folder, what it showed, and the conversation its agent had open.
    @discardableResult
    func reopenClosed() -> Bool {
        guard let item = closed.popLast() else { return false }
        switch item.place {
        case let .beside(id, axis, first, ratio):
            guard let panel = item.node.build(agents: true, earlier: item.earlier) as? PanelView else { return false }
            let sessions = workspaces.flatMap(\.sessions)
            if let session = sessions.first(where: { $0.allPanels().contains { $0.id == id } }),
               let neighbour = session.allPanels().first(where: { $0.id == id }) {
                reveal(neighbour, in: session)
                _ = session.split(neighbour, axis: axis, placing: panel, inFront: first, share: ratio)
            } else if let session = current {
                // What it was beside has gone too, so it goes beside you.
                _ = session.split(axis: .horizontal, placing: panel)
            } else {
                addSession(panel, to: activeWorkspace, show: true)
            }
        case let .session(name, index):
            let workspace = workspaces.firstIndex { $0.name == name } ?? activeWorkspace
            guard workspaces.indices.contains(workspace) else { return false }
            let session = Session(frame: content.bounds, Layout.Group(root: item.node, focused: nil), agents: true, earlier: item.earlier)
            adopt(session)
            let at = min(index, workspaces[workspace].sessions.count)
            workspaces[workspace].sessions.insert(session, at: at)
            workspaces[workspace].collapsed = false
            select(workspace: workspace, session: at)
        }
        refresh()
        return true
    }

    // MARK: - Agent status

    private func activityChanged(
        in session: Session, terminal: TerminalView, old: AgentActivity?, new: AgentActivity?
    ) {
        if let new, new.state != old?.state, let event = AgentEvent(new.state), !terminal.hasKeyboard {
            // Wait a moment first: an agent that answers its own question, or
            // starts the next step straight away, did not need you.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self, weak terminal] in
                guard let terminal, !terminal.hasKeyboard else { return }
                // Gone because it was seen still counts; moved on does not.
                let now = terminal.activity?.state
                if now == new.state || (now == nil && new.state.waitsToBeSeen) { Sounds.shared.play(event) }
                if now == new.state { self?.notify(of: event, from: terminal, message: new.message) }
            }
        }
        // This arrives while the terminal is still parsing, so react after it.
        DispatchQueue.main.async { [weak self] in
            self?.markSeenIfVisible()
            self?.refresh()
        }
    }

    /// An agent has news while you are in another app. In Jet, the sidebar
    /// says it already.
    private func notify(of event: AgentEvent, from terminal: TerminalView, message: String) {
        guard !NSApp.isActive, let pane = terminal.paneID else { return }
        let agent = agents.first { $0.id == pane }
        let words = [AgentEvent.blocked: "needs you", .done: "finished", .error: "failed"][event]!
        Notifier.shared.post(.init(
            pane: pane, title: "\(agent?.name ?? terminal.program ?? "An agent") \(words)", body: message.isEmpty ? agent?.folder ?? "" : message
        ))
    }

    /// A program asked for one itself. An agent that reports its state has said
    /// it that way already.
    private func notify(for terminal: TerminalView, in session: Session, title: String, body: String) {
        let isInView = session === front && (session === dropped || NSApp.isActive && window?.isKeyWindow == true)
        guard !terminal.isReporting, !isInView, let pane = terminal.paneID,
              Date().timeIntervalSince(lastNotes[pane] ?? .distantPast) > 1 else { return }
        let title = AgentRecords.clean(title), body = AgentRecords.clean(body)
        guard !title.isEmpty || !body.isEmpty else { return }
        lastNotes[pane] = Date()
        Notifier.shared.post(.init(pane: pane, title: title.isEmpty ? terminal.program ?? terminal.title : title, body: body))
    }

    /// A command took long enough that you went to do something else.
    private func notify(of command: LongCommand, from terminal: TerminalView) {
        guard !NSApp.isActive, !terminal.hasKeyboard, Notifier.shared.tellsOfCommands, let pane = terminal.paneID else { return }
        let failed = command.exitCode.map { $0 != 0 } ?? false
        let folder = terminal.session.workingDirectory().map { " in \(($0 as NSString).abbreviatingWithTildeInPath)" } ?? ""
        Notifier.shared.post(.init(
            pane: pane, title: "\(command.program ?? "A command") \(failed ? "failed" : "finished")",
            body: (failed ? "Exit code \(command.exitCode!) after " : "After ") + command.length + folder
        ))
    }

    // MARK: - Drop-down

    /// The session in the drop-down terminal, once there has been one.
    private(set) var dropped: Session?
    /// The session the keyboard is in.
    var front: Session? { dropped?.window?.isKeyWindow == true ? dropped : current }

    func drop() -> Session {
        let session = Session(frame: content.bounds, panel: PanelView(TerminalView(directory: nil)))
        adopt(session)
        session.removeFromSuperview()
        session.onEmpty = { [weak self, weak session] _ in
            DropDown.shared.hide()
            session?.tearDown()
            session?.removeFromSuperview()
            self?.dropped = nil
        }
        dropped = session
        return session
    }

    /// As Jet quits and the rest stays: a shell nobody is using isn't kept.
    func endIdleDrop() {
        guard let session = dropped, session.allPanels().compactMap(\.terminal).allSatisfy({ $0.session.foregroundProgram() == nil && $0.session.backgroundPrograms().isEmpty }) else { return }
        dropped = nil
        session.tearDown()
    }

    /// The session on screen in the front window has been seen.
    private func markSeenIfVisible() {
        guard window?.isKeyWindow == true, let current else { return }
        current.markSeen()
        Notifier.shared.clear(current.allPanels().map(\.id))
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

    func selectNext(by step: Int = 1) {
        guard let workspace = workspaces[safe: activeWorkspace], workspace.sessions.count > 1 else { return }
        select(workspace: activeWorkspace, session: (workspace.selected + step + workspace.sessions.count) % workspace.sessions.count)
    }

    func closeCurrentSession() {
        if let current { close(session: current) }
    }

    /// ⌘W: the pane in front, or its session if it is the last one there.
    func closePaneAsking() {
        guard let session = front, let panel = session.focused else { return }
        askToClose([panel]) { [weak session, weak panel] in session?.close(panel) }
    }

    /// ⇧⌘W: the session in front, with every pane in it.
    func closeSessionAsking() {
        guard let session = current else { return }
        askToClose(session.allPanels()) { [weak self, weak session] in
            if let session { self?.close(session: session) }
        }
    }

    /// Closing stops whatever runs in these panes, and nothing brings that
    /// back, so say what it is first. A background task's pane goes back to the
    /// list rather than stopping, and doesn't count.
    func askToClose(_ panels: [PanelView], then: @escaping () -> Void) {
        var programs: [String] = []
        for panel in panels where task(of: panel) == nil {
            guard let terminal = panel.terminal else { continue }
            let front = terminal.editor?.program ?? terminal.program
            for name in [front].compactMap({ $0 }) + terminal.session.backgroundPrograms() where !programs.contains(name) {
                programs.append(name)
            }
        }
        guard Preferences.asksBeforeClosing, !programs.isEmpty, let window = panels.first?.window ?? window else { return then() }

        let whole = front.map { session in panels.count > 1 || session.allPanels().count == 1 } ?? false
        let alert = NSAlert()
        alert.messageText = whole ? "Close this session?" : "Close this pane?"
        let shown = programs.count > 4 ? programs.prefix(3) + ["\(programs.count - 3) more"] : programs[...]
        // Agents come back in their conversations, and programs that said how
        // they start again do; nothing else that was running does.
        let returning = panels.compactMap { $0.terminal }.filter { $0.resume != nil }.compactMap(\.program)
        let resumable = programs.allSatisfy { Conversation.agents.contains($0) || returning.contains($0) }
        alert.informativeText = "\(ListFormatter.localizedString(byJoining: Array(shown))) \(programs.count == 1 ? "is" : "are") still running, "
            + "and closing stops \(programs.count == 1 ? "it" : "them"). You can bring the \(whole ? "session" : "pane") back"
            + (resumable ? ", as it was." : ", but not what was running.")
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don't ask again"
        alert.beginSheetModal(for: window) { answer in
            guard answer == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on { Preferences.asksBeforeClosing = false }
            then()
        }
    }

    /// Close one session by identity: a shell can exit in a session that is not
    /// the one on screen.
    func close(session: Session, byHand: Bool = true) {
        guard
            let workspaceIndex = workspaces.firstIndex(where: { $0.sessions.contains { $0 === session } }),
            let index = workspaces[workspaceIndex].sessions.firstIndex(where: { $0 === session })
        else { return }
        let workspace = workspaces[workspaceIndex]
        // A task's pane goes back to the background rather than closing.
        if byHand, !session.allPanels().contains(where: { task(of: $0) != nil }), let kept = remember(session.allPanels(), as: { session.arrangement?.root }) {
            keepClosed(Closed(node: kept.0, earlier: kept.1, place: .session(workspace.name, index)))
        }

        // Nobody closes the welcome to leave: a terminal is what comes next.
        if workspaces.count == 1, workspace.sessions.count == 1, session.allPanels().allSatisfy({ $0.welcome != nil }) {
            Preferences.isWelcomed = true
            addSession()
        }

        session.tearDown()
        session.removeFromSuperview()
        workspace.sessions.remove(at: index)

        if workspace.sessions.isEmpty {
            // The last workspace stays, empty, and the start page shows.
            if workspaces.count > 1 {
                workspaces.remove(at: workspaceIndex)
                if workspaceIndex < activeWorkspace || activeWorkspace == workspaces.count {
                    activeWorkspace -= 1
                }
            }
        } else if index < workspace.selected || workspace.selected == workspace.sessions.count {
            workspace.selected -= 1
        }
        show()
    }

    func toggleSidebar() {
        sidebarVisible.toggle()
        // Its button is about to go.
        if !sidebarVisible { sidebar.closeAgents() }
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
        model.openScreen = { [weak self] name in
            guard let self, let place = self.find(pane: id) else { return }
            try self.openScreen(name, beside: place)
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

    /// In the terminal you are in, one beside whatever else that is, or a new
    /// session with nothing open.
    private func run(_ command: String) {
        guard let session = current, let panel = session.focused else {
            addSession()?.focused?.terminal?.run(command)
            return
        }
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
                    let panes = session.allPanels().map(Self.info)
                    let front = panes.first { $0.id == session.focused?.id }
                    return TabInfo(
                        title: front?.title ?? "", detail: front?.detail ?? "", activity: session.activity,
                        panes: panes, focused: front?.id, expanded: session.isExpanded && panes.count > 1
                    )
                },
                selected: workspace.selected
            )
        }
        sidebar.activeWorkspace = activeWorkspace
        sidebar.boxes = BoxInfo.running
        sidebar.screens = BoxInfo.graphical
        sidebar.tasks = tasks.map { TaskInfo(id: $0.panel.id, title: $0.title, command: $0.command, time: $0.time, state: $0.state) }
        sidebar.newVersion = MainActor.assumeIsolated { Updates.shared.available }
        let agents = self.agents
        sidebar.agents = agents
        // The Dock says how many are asking, so you know before you switch.
        let asking = agents.filter { $0.state == .blocked }.count
        let badge = asking == 0 ? nil : String(asking)
        if NSApp.dockTile.badgeLabel != badge { NSApp.dockTile.badgeLabel = badge }

        // With the rail closed nothing else on screen says an agent is stuck.
        let others = workspaces.flatMap(\.sessions).filter { $0 !== current } + tasks.compactMap(\.shelf)
        let waiting = others.contains { $0.activity?.state == .blocked }
        railToggle.highlighted = !sidebarVisible && waiting

        for panel in [current, dropped].compactMap({ $0 }).flatMap({ $0.allPanels() }) { panel.refreshHeading() }
        for session in [current, dropped].compactMap({ $0 }) {
            for project in session.allPanels().compactMap(\.project) where project.hasComments { project.reviewers = reviewers(for: project, in: session) }
        }
        noteConversations()
        saveLayout()
    }

    private static func info(_ panel: PanelView) -> PaneInfo {
        // An idle shell is named by its folder already.
        let program = panel.terminal.map { $0.editor?.program ?? $0.program ?? $0.host?.program } ?? panel.heading.program
        let folder = panel.terminal?.session.workingDirectory().map { (($0 as NSString).abbreviatingWithTildeInPath as NSString).lastPathComponent }
        return PaneInfo(
            id: panel.id, title: panel.content.title, detail: program == nil ? "" : folder ?? "",
            program: program ?? panel.terminal.flatMap { $0.host == nil ? $0.session.shellName : nil },
            activity: panel.terminal?.activity
        )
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
