import AppKit

/// A saved command: an icon in the rail that types itself into the focused pane.
struct Bookmark: Codable, Equatable {
    var name: String
    var command: String

    /// The program a bookmark runs, so it can wear that program's icon.
    var program: String {
        command.split(separator: " ").first.map(String.init) ?? command
    }
}

/// What to call a pane, where it is, and the program for its icon.
struct PaneInfo: Equatable {
    var id: String
    var title: String
    var detail: String
    var program: String?
    var activity: AgentActivity?
}

/// What the rail needs to know about a session: the pane it goes by, and all of
/// them.
struct TabInfo: Equatable {
    var title: String
    var detail: String
    var activity: AgentActivity?
    var panes: [PaneInfo]
    var focused: String?
    /// Its panes are listed under it.
    var expanded: Bool

    static let mostIcons = 3

    /// The panes whose icons fit, in the order they are on screen. Past three,
    /// an agent with something to say comes first, then the pane in use.
    var shown: [PaneInfo] {
        guard panes.count > Self.mostIcons else { return panes }
        func rank(_ pane: PaneInfo) -> Int { (pane.activity?.state.rawValue ?? 0) * 2 + (pane.id == focused ? 1 : 0) }
        let chosen = panes.enumerated().sorted { (rank($1.element), $0.offset) < (rank($0.element), $1.offset) }.prefix(Self.mostIcons)
        return chosen.sorted { $0.offset < $1.offset }.map(\.element)
    }
}

/// One workspace in the rail: a named group of sessions.
struct WorkspaceInfo: Equatable {
    var name: String
    var colorIndex: Int
    var collapsed: Bool
    var sessions: [TabInfo]
    var selected: Int
}

/// Workspace tints. Index 0 is "no colour", which draws no dot at all.
enum WorkspacePalette {
    static let names = ["Default", "Blue", "Green", "Amber", "Red", "Violet", "Teal"]

    static func color(_ index: Int, dark: Bool) -> NSColor? {
        switch index {
        case 1: return dark ? Palette.hex(0x6aa8ff) : Palette.hex(0x2f6bb0)
        case 2: return dark ? Palette.hex(0x7fd6a8) : Palette.hex(0x2c7d5b)
        case 3: return dark ? Palette.hex(0xe3c069) : Palette.hex(0x8a6a1f)
        case 4: return dark ? Palette.hex(0xe8896a) : Palette.hex(0xa2452a)
        case 5: return dark ? Palette.hex(0xb6a4e8) : Palette.hex(0x6b53b8)
        case 6: return dark ? Palette.hex(0x7fd0d0) : Palette.hex(0x2b7575)
        default: return nil
        }
    }
}

/// The session rail. Everything lives here: workspaces as muted headers, their
/// sessions underneath. There is no tab strip and no filter — the rail is
/// short enough to read.
final class SidebarView: NSView, NSTextFieldDelegate {
    static let width: CGFloat = 220

    var workspaces: [WorkspaceInfo] = [] {
        didSet { if oldValue != workspaces { needsLayout = true; needsDisplay = true } }
    }
    var activeWorkspace = 0 {
        didSet { if oldValue != activeWorkspace { needsLayout = true; needsDisplay = true } }
    }
    var bookmarks: [Bookmark] = [] {
        didSet { if oldValue != bookmarks { needsLayout = true; needsDisplay = true } }
    }

    var onSelectSession: ((Int, Int) -> Void)?
    var onSelectPane: ((String) -> Void)?
    var onNewSession: (() -> Void)?
    /// What a right-click on + offers: other shells.
    var newSessionMenu: (() -> NSMenu?)?
    var onOpenProject: (() -> Void)?
    var onNewWorkspace: (() -> Void)?
    var onOpenTask: ((String) -> Void)?
    var onEndTask: ((String) -> Void)?
    var onRename: ((Int, String) -> Void)?
    var onColor: ((Int, Int) -> Void)?
    var onHeaderClick: ((Int) -> Void)?
    var onAddBookmark: ((String) -> Void)?
    var onRunBookmark: ((Int) -> Void)?
    var onRemoveBookmark: ((Int) -> Void)?
    /// An inline field closed and the keyboard is free again.
    var onEndEditing: (() -> Void)?

    /// Everything in the rail that answers to the pointer.
    private enum Target: Hashable {
        case bookmark(Int)
        case addBookmark
        case workspace(Int)
        case session(workspace: Int, session: Int)
        case pane(String)
    }

    /// Where an agent's state goes: over a pane's icon, in its session's row or
    /// in its own, or beside the chevron of a folded workspace.
    private enum Mark: Hashable {
        case workspace(Int)
        case icon(String)
        case row(String)
    }

    private var targets: [(target: Target, rect: NSRect)] = []
    private var hovered: Target? {
        didSet { if oldValue != hovered { needsDisplay = true } }
    }

    private let newSession = ChromeButton(symbol: "plus", label: "New session (⌘T)")
    private let newWorkspace = ChromeButton(symbol: "folder.badge.plus", label: "New workspace (⇧⌘N)")

    private let openProject = ChromeButton(symbol: "arrow.triangle.branch", label: "Changes, files and history (⌥⌘G)")
    private let agentsButton = AgentsButton()
    private let agentsList = AgentsList()
    private let remoteButton = ChromeButton(symbol: "network", label: "Connect to another computer")
    var onOpenRemote: (() -> Void)?
    private var agentsPopover: Popover?
    /// Every agent in the window, the ones that need you first.
    var agents: [AgentInfo] = [] {
        didSet {
            guard oldValue != agents else { return }
            agentsButton.state = AgentInfo.most(agents)
            agentsList.agents = agents
            agentsPopover?.wanted = agentsList.wanted
        }
    }
    var onSelectAgent: ((String) -> Void)?
    private let boxesButton = CountButton(.box, name: "boxes running", label: "Boxes")
    private let boxesList = BoxesList()
    var onSelectBox: ((String) -> Void)?
    var onStopBox: ((String) -> Void)?
    private var boxesPopover: Popover?
    /// Linux VMs running for agents.
    var boxes: [BoxInfo] = [] {
        didSet {
            guard oldValue != boxes else { return }
            boxesList.boxes = boxes
            boxesButton.count = boxes.count
            boxesPopover?.wanted = boxesList.wanted
            if boxes.isEmpty { boxesPopover?.close() }
            needsLayout = true
        }
    }
    private let screensButton = CountButton(.screen, name: "graphical boxes running", label: "Graphical boxes")
    private let screensList = BoxesList()
    var onSelectScreen: ((String) -> Void)?
    var onStopScreen: ((String) -> Void)?
    private var screensPopover: Popover?
    /// Linux computers with screens.
    var screens: [BoxInfo] = [] {
        didSet {
            guard oldValue != screens else { return }
            screensList.boxes = screens
            screensButton.count = screens.count
            screensPopover?.wanted = screensList.wanted
            if screens.isEmpty { screensPopover?.close() }
            needsLayout = true
        }
    }
    private let tasksButton = CountButton(.tasks, name: "background tasks", label: "Background tasks")
    private let tasksList = TasksList()
    private var tasksPopover: Popover?
    var tasks: [TaskInfo] {
        get { tasksList.tasks }
        set {
            guard newValue != tasksList.tasks else { return }
            tasksList.tasks = newValue
            tasksButton.count = newValue.count
            tasksPopover?.wanted = tasksList.wanted
            if newValue.isEmpty { tasksPopover?.close() }
            needsLayout = true
        }
    }
    private let update = UpdateButton()
    private let footerHeight: CGFloat = 42
    /// The row for boxes and tasks, above the footer, while there are any.
    private let runningRow: CGFloat = ChromeButton.size + 4
    private var hasRunningRow: Bool { !boxes.isEmpty || !screens.isEmpty || !tasks.isEmpty }
    /// A newer Jet there is to get.
    var newVersion: String? {
        didSet {
            guard oldValue != newVersion else { return }
            update.version = newVersion
            needsLayout = true
        }
    }

    private var renameField: InlineField?
    private var renaming: Int?
    private var bookmarkField: InlineField?
    /// One per working agent on screen, keyed by where it is.
    private var dots: [Mark: WorkingDots] = [:]

    private let inset: CGFloat = 10
    private let rowHeight: CGFloat = 30
    private let sectionHeight: CGFloat = 26
    private let tileHeight: CGFloat = 40
    private let tileGap: CGFloat = 6
    private let columns = 4

    private var scrollOffset: CGFloat = 0
    private var contentHeight: CGFloat = 0
    /// Tooltip owners are not retained by AppKit, so they are kept here.
    private var tips: [(rect: NSRect, text: NSString)] = []

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        newSession.onClick = { [weak self] in self?.onNewSession?() }
        newSession.contextMenu = { [weak self] in self?.newSessionMenu?() }
        newWorkspace.onClick = { [weak self] in self?.onNewWorkspace?() }
        openProject.onClick = { [weak self] in self?.onOpenProject?() }
        openProject.pointSize = Chrome.footSize
        remoteButton.pointSize = Chrome.footSize
        addSubview(openProject)
        agentsButton.onClick = { [weak self] in self?.toggleAgents() }
        agentsList.onSelect = { [weak self] id in
            self?.agentsPopover?.close()
            self?.onSelectAgent?(id)
        }
        addSubview(agentsButton)
        remoteButton.onClick = { [weak self] in self?.onOpenRemote?() }
        addSubview(remoteButton)
        update.onClick = { MainActor.assumeIsolated { Updates.shared.get() } }
        update.onResize = { [weak self] in self?.placeUpdate() }
        addSubview(update)
        tasksList.onOpen = { [weak self] id in
            self?.tasksPopover?.close()
            self?.onOpenTask?(id)
        }
        tasksList.onEnd = { [weak self] in self?.onEndTask?($0) }
        tasksButton.onClick = { [weak self] in self?.toggleTasks() }
        boxesButton.onClick = { [weak self] in self?.toggleBoxes() }
        boxesList.onSelect = { [weak self] name in
            self?.boxesPopover?.close()
            self?.onSelectBox?(name)
        }
        boxesList.onStop = { [weak self] in self?.onStopBox?($0) }
        screensList.graphical = true
        screensButton.onClick = { [weak self] in self?.toggleScreens() }
        screensList.onSelect = { [weak self] name in
            self?.screensPopover?.close()
            self?.onSelectScreen?(name)
        }
        screensList.onStop = { [weak self] in self?.onStopScreen?($0) }
        screensButton.isHidden = true
        addSubview(screensButton)
        boxesButton.isHidden = true
        tasksButton.isHidden = true
        addSubview(boxesButton)
        addSubview(tasksButton)
        addSubview(newSession)
        addSubview(newWorkspace)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let size = ChromeButton.size
        let y = (Chrome.barHeight - size) / 2
        newWorkspace.frame = NSRect(x: bounds.width - inset - size, y: y, width: size, height: size)
        newSession.frame = NSRect(x: newWorkspace.frame.minX - size - 2, y: y, width: size, height: size)
        openProject.frame = NSRect(x: inset, y: bounds.height - (footerHeight + size) / 2, width: size, height: size)
        agentsButton.frame = openProject.frame.offsetBy(dx: size + 2, dy: 0)
        remoteButton.frame = agentsButton.frame.offsetBy(dx: size + 2, dy: 0)
        // What is running, each only while something is, on a row of their
        // own above, so they never crowd the buttons below.
        var x = inset
        for (button, isShown) in [(boxesButton, !boxes.isEmpty), (screensButton, !screens.isEmpty), (tasksButton, !tasks.isEmpty)] {
            button.isHidden = !isShown
            guard isShown else { continue }
            button.frame = NSRect(x: x, y: openProject.frame.minY - runningRow, width: button.width, height: size)
            x = button.frame.maxX + 2
        }
        placeUpdate()
        arrange()
    }

    /// It grows to the left, up to the other buttons.
    private func placeUpdate() {
        let size = UpdateButton.size
        update.room = max(size, bounds.width - inset - remoteButton.frame.maxX - 6)
        update.frame = NSRect(x: bounds.width - inset - update.width, y: openProject.frame.midY - size / 2, width: update.width, height: size)
    }

    // MARK: - Agents

    /// Open the list of agents above its button, or close it.
    func toggleAgents() {
        if let agentsPopover { return agentsPopover.close() }
        guard let host = superview else { return }
        // Pressing the button while it is open closes it on the way down, so
        // the click that follows must not open it again.
        guard Date().timeIntervalSince(agentsClosed) > 0.3 else { return }
        let popover = Popover(agentsList, size: agentsList.wanted)
        popover.onClose = { [weak self] in
            self?.agentsPopover = nil
            self?.agentsButton.isOpen = false
            self?.agentsClosed = Date()
        }
        agentsPopover = popover
        agentsButton.isOpen = true
        popover.show(in: host, beside: agentsButton)
    }

    func closeAgents() { agentsPopover?.close() }

    // MARK: - Boxes and tasks

    private var boxesClosed = Date.distantPast
    private var tasksClosed = Date.distantPast
    private var screensClosed = Date.distantPast

    func toggleScreens() {
        if let screensPopover { return screensPopover.close() }
        guard let host = superview, !screens.isEmpty, Date().timeIntervalSince(screensClosed) > 0.3 else { return }
        let popover = Popover(screensList, size: screensList.wanted)
        popover.onClose = { [weak self] in
            self?.screensPopover = nil
            self?.screensButton.isOpen = false
            self?.screensClosed = Date()
        }
        screensPopover = popover
        screensButton.isOpen = true
        popover.show(in: host, beside: screensButton)
    }

    func toggleBoxes() {
        if let boxesPopover { return boxesPopover.close() }
        guard let host = superview, !boxes.isEmpty, Date().timeIntervalSince(boxesClosed) > 0.3 else { return }
        let popover = Popover(boxesList, size: boxesList.wanted)
        popover.onClose = { [weak self] in
            self?.boxesPopover = nil
            self?.boxesButton.isOpen = false
            self?.boxesClosed = Date()
        }
        boxesPopover = popover
        boxesButton.isOpen = true
        popover.show(in: host, beside: boxesButton)
    }

    func toggleTasks() {
        if let tasksPopover { return tasksPopover.close() }
        guard let host = superview, !tasks.isEmpty, Date().timeIntervalSince(tasksClosed) > 0.3 else { return }
        let popover = Popover(tasksList, size: tasksList.wanted)
        popover.onClose = { [weak self] in
            self?.tasksPopover = nil
            self?.tasksButton.isOpen = false
            self?.tasksClosed = Date()
        }
        tasksPopover = popover
        tasksButton.isOpen = true
        popover.show(in: host, beside: tasksButton)
    }

    var agentsShown: Bool { agentsButton.isOpen }
    private var agentsClosed = Date.distantPast

    // MARK: - Arranging

    /// Work out where everything goes. Drawing, the pointer, tooltips and the
    /// moving dots all read from this one pass.
    private func arrange() {
        targets = []
        let width = bounds.width - inset * 2
        let top = viewport.minY + 6 - scrollOffset
        var y = top

        if bookmarks.isEmpty {
            targets.append((.addBookmark, NSRect(x: inset, y: y, width: width, height: rowHeight - 2)))
        } else {
            let tileWidth = (width - tileGap * CGFloat(columns - 1)) / CGFloat(columns)
            for index in 0...bookmarks.count {
                let rect = NSRect(
                    x: inset + CGFloat(index % columns) * (tileWidth + tileGap),
                    y: y + CGFloat(index / columns) * (tileHeight + tileGap),
                    width: tileWidth, height: tileHeight
                )
                targets.append((index == bookmarks.count ? .addBookmark : .bookmark(index), rect))
            }
        }
        y = targets.last?.rect.maxY ?? y
        if let field = bookmarkField {
            field.frame = fieldRect(below: y, top: top)
            y = field.frame.maxY
        }
        y += 14

        for (workspaceIndex, workspace) in workspaces.enumerated() {
            targets.append((.workspace(workspaceIndex), NSRect(x: inset, y: y, width: width, height: sectionHeight)))
            y += sectionHeight
            if workspace.collapsed { y += 6; continue }
            for sessionIndex in workspace.sessions.indices {
                targets.append((
                    .session(workspace: workspaceIndex, session: sessionIndex),
                    NSRect(x: inset, y: y, width: width, height: rowHeight - 2)
                ))
                y += rowHeight
                let tab = workspace.sessions[sessionIndex]
                guard tab.expanded, tab.panes.count > 1 else { continue }
                for pane in tab.panes {
                    targets.append((.pane(pane.id), NSRect(x: inset + 18, y: y, width: width - 18, height: rowHeight - 4)))
                    y += rowHeight - 2
                }
                y += 4
            }
            y += 12
        }
        contentHeight = y - top + 6
        refreshTips()
        placeDots()
    }

    /// With no saved commands the field replaces the row that opened it;
    /// otherwise it takes a line of its own below the grid.
    private func fieldRect(below y: CGFloat, top: CGFloat) -> NSRect {
        NSRect(
            x: inset, y: bookmarks.isEmpty ? top : y + 8,
            width: bounds.width - inset * 2, height: rowHeight - 2
        )
    }

    /// A folded workspace speaks for the sessions you can't see.
    private func activity(for target: Target) -> AgentActivity? {
        switch target {
        case let .session(workspace, session):
            return workspaces[safe: workspace]?.sessions[safe: session]?.activity
        case let .workspace(index):
            guard let workspace = workspaces[safe: index], workspace.collapsed else { return nil }
            return workspace.sessions.compactMap(\.activity).max { $0.state < $1.state }
        case let .pane(id):
            return pane(id)?.activity
        default:
            return nil
        }
    }

    private func pane(_ id: String) -> PaneInfo? {
        workspaces.lazy.flatMap(\.sessions).flatMap(\.panes).first { $0.id == id }
    }

    /// The nth icon along a row, or the circle after the last of them.
    private func iconRect(_ index: Int, in rect: NSRect) -> NSRect {
        NSRect(x: rect.minX + 8 + CGFloat(index) * 19, y: rect.midY - 7.5, width: 15, height: 15)
    }

    /// Every place in a row that can show an agent's state.
    private func marks(for target: Target, in rect: NSRect) -> [(mark: Mark, rect: NSRect, state: AgentState)] {
        switch target {
        case let .workspace(index):
            guard let activity = activity(for: target) else { return [] }
            return [(.workspace(index), NSRect(x: rect.maxX - 42, y: rect.midY - 7.5, width: 15, height: 15), activity.state)]
        case let .session(workspace, session):
            let shown = workspaces[safe: workspace]?.sessions[safe: session]?.shown ?? []
            return shown.enumerated().map { (.icon($1.id), iconRect($0, in: rect), $1.activity?.state ?? .idle) }
        case let .pane(id):
            return [(.row(id), iconRect(0, in: rect), activity(for: target)?.state ?? .idle)]
        default:
            return []
        }
    }

    private func placeDots() {
        let theme = Theme.current
        var stale = dots
        for (target, rect) in targets where rect.minY >= viewport.minY - 4 && rect.maxY <= viewport.maxY + 4 {
            for (key, mark, state) in marks(for: target, in: rect) where state == .working {
                let view = stale.removeValue(forKey: key) ?? {
                    let fresh = WorkingDots(frame: .zero)
                    dots[key] = fresh
                    addSubview(fresh, positioned: .below, relativeTo: openProject)
                    return fresh
                }()
                let size = WorkingDots.size
                view.frame = NSRect(
                    x: mark.midX - size.width / 2, y: mark.midY - size.height / 2,
                    width: size.width, height: size.height
                )
                view.color = theme.ink
            }
        }
        for (key, view) in stale {
            view.removeFromSuperview()
            dots[key] = nil
        }
    }

    /// The middle of the first row of bookmarks, for the start page to point at.
    var bookmarksY: CGFloat { Chrome.barHeight + 6 + (bookmarks.isEmpty ? rowHeight - 2 : tileHeight) / 2 }

    private func rect(of target: Target) -> NSRect? {
        targets.first { $0.target == target }?.rect
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current
        // Scrolled rows disappear under the title bar rather than through it.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: viewport).addClip()

        drawBookmarks(theme: theme)
        drawSessions(theme: theme)
    }

    private var viewport: NSRect {
        NSRect(
            x: 0, y: Chrome.barHeight,
            width: bounds.width, height: max(0, bounds.height - Chrome.barHeight - footerHeight - (hasRunningRow ? runningRow : 0))
        )
    }

    private func fill(_ rect: NSRect, _ color: NSColor, radius: CGFloat = 7) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    /// Saved commands, four across, with the way to add another at the end.
    private func drawBookmarks(theme: Theme) {
        for (index, bookmark) in bookmarks.enumerated() {
            guard let rect = rect(of: .bookmark(index)) else { continue }
            let hot = hovered == .bookmark(index)
            fill(rect, hot ? theme.pressedGlass : theme.hoverGlass, radius: 9)
            Chrome.drawProgram(
                bookmark.program,
                in: NSRect(x: rect.midX - 10, y: rect.midY - 10, width: 20, height: 20),
                color: hot ? theme.ink : theme.secondary
            )
        }

        guard let add = rect(of: .addBookmark) else { return }
        let hot = hovered == .addBookmark
        let ink = hot ? theme.ink : theme.secondary
        if bookmarks.isEmpty {
            guard bookmarkField == nil else { return }
            if hot { fill(add, theme.hoverGlass) }
            Chrome.draw("plus", in: NSRect(x: add.minX + 9, y: add.midY - 6, width: 12, height: 12), color: ink)
            Chrome.text(
                "Save a command",
                in: NSRect(x: add.minX + 30, y: add.minY, width: add.width - 38, height: add.height),
                font: .systemFont(ofSize: 13), color: ink
            )
        } else {
            if hot { fill(add, theme.hoverGlass, radius: 9) }
            Chrome.draw(
                "plus",
                in: NSRect(x: add.midX - 6, y: add.midY - 6, width: 12, height: 12),
                color: hot ? theme.ink : theme.tertiary
            )
        }
    }

    private func drawSessions(theme: Theme) {
        for (workspaceIndex, workspace) in workspaces.enumerated() {
            let active = workspaceIndex == activeWorkspace
            if let header = rect(of: .workspace(workspaceIndex)) {
                drawHeader(workspace, index: workspaceIndex, in: header, theme: theme, active: active)
            }
            for (sessionIndex, tab) in workspace.sessions.enumerated() {
                let target = Target.session(workspace: workspaceIndex, session: sessionIndex)
                guard let rect = rect(of: target) else { continue }
                drawRow(
                    tab, target: target, in: rect, theme: theme,
                    selected: active && sessionIndex == workspace.selected,
                    hot: hovered == target
                )
                guard tab.expanded else { continue }
                for pane in tab.panes {
                    guard let rect = self.rect(of: .pane(pane.id)) else { continue }
                    drawPane(
                        pane, in: rect, theme: theme,
                        focused: active && sessionIndex == workspace.selected && pane.id == tab.focused,
                        hot: hovered == .pane(pane.id)
                    )
                }
            }
        }
    }

    private func drawHeader(_ workspace: WorkspaceInfo, index: Int, in header: NSRect, theme: Theme, active: Bool) {
        let target = Target.workspace(index)
        let hot = hovered == target
        let color = hot ? theme.ink : (active ? theme.secondary : theme.tertiary)

        var textX = header.minX + 9
        if let tint = WorkspacePalette.color(workspace.colorIndex, dark: theme.isDark) {
            tint.setFill()
            NSBezierPath(ovalIn: NSRect(x: textX, y: header.midY - 3.5, width: 7, height: 7)).fill()
            textX += 14
        }
        let activity = activity(for: target)
        Chrome.text(
            workspace.name,
            in: NSRect(
                x: textX, y: header.minY,
                width: header.maxX - textX - (activity == nil ? 24 : 48), height: header.height
            ),
            font: .systemFont(ofSize: 12, weight: .medium), color: color
        )
        // The chevron matters when there is something folded away or the pointer
        // is here to fold it; otherwise it is noise on every row.
        if hot || workspace.collapsed {
            Chrome.draw(
                workspace.collapsed ? "chevron.right" : "chevron.down",
                in: NSRect(x: header.maxX - 18, y: header.midY - 4.5, width: 9, height: 9),
                color: color, weight: .semibold
            )
        }
        for mark in marks(for: target, in: header) { AgentMark.draw(mark.state, in: mark.rect, theme: theme) }
    }

    private func drawRow(
        _ tab: TabInfo, target: Target, in rect: NSRect, theme: Theme, selected: Bool, hot: Bool
    ) {
        if selected { fill(rect, theme.pressedGlass) } else if hot { fill(rect, theme.hoverGlass) }

        let ink = selected || hot ? theme.ink : theme.secondary
        let shown = tab.shown
        for (pane, mark) in zip(shown, marks(for: target, in: rect)) { drawIcon(of: pane, in: mark.rect, theme: theme, color: ink) }
        var icons = shown.count
        if tab.panes.count > icons {
            drawMore(tab.panes.count - icons, in: iconRect(icons, in: rect), theme: theme, color: ink)
            icons += 1
        }

        // Room for the chevron even while it is away, so the name stays put.
        let several = tab.panes.count > 1
        if several, hot || tab.expanded {
            Chrome.draw(
                tab.expanded ? "chevron.down" : "chevron.right",
                in: NSRect(x: rect.maxX - 18, y: rect.midY - 4.5, width: 9, height: 9), color: ink, weight: .semibold
            )
        }
        drawNames(
            tab.title, detail: tab.detail, activity: tab.activity,
            from: iconRect(max(0, icons - 1), in: rect).maxX + 7, to: rect.maxX - (several ? 22 : 9), in: rect,
            font: .systemFont(ofSize: 13, weight: selected ? .medium : .regular), color: ink, quiet: selected ? theme.secondary : theme.tertiary, theme: theme
        )
    }

    /// One pane of a session that is open in the rail.
    private func drawPane(_ pane: PaneInfo, in rect: NSRect, theme: Theme, focused: Bool, hot: Bool) {
        if hot { fill(rect, theme.hoverGlass) }
        let ink = focused || hot ? theme.ink : theme.secondary
        let icon = iconRect(0, in: rect)
        drawIcon(of: pane, in: icon, theme: theme, color: ink)
        drawNames(
            pane.title, detail: pane.detail, activity: pane.activity, from: icon.maxX + 7, to: rect.maxX - 9, in: rect,
            font: .systemFont(ofSize: 12, weight: focused ? .medium : .regular), color: ink, quiet: theme.tertiary, theme: theme
        )
    }

    private func drawIcon(of pane: PaneInfo, in rect: NSRect, theme: Theme, color: NSColor) {
        if !AgentMark.draw(pane.activity?.state ?? .idle, in: rect, theme: theme) { Chrome.drawProgram(pane.program, in: rect, color: color) }
    }

    /// How many more panes there are than icons.
    private func drawMore(_ count: Int, in rect: NSRect, theme: Theme, color: NSColor) {
        let circle = rect.insetBy(dx: -1.5, dy: -1.5).offsetBy(dx: 1, dy: 0)
        fill(circle, theme.pressedGlass, radius: circle.width / 2)
        let text = NSAttributedString(string: "+\(count)", attributes: [
            .font: NSFont.systemFont(ofSize: count > 9 ? 7.5 : 9, weight: .semibold), .foregroundColor: color,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: circle.midX - size.width / 2, y: circle.midY - size.height / 2))
    }

    private func drawNames(
        _ title: String, detail: String, activity: AgentActivity?, from left: CGFloat, to right: CGFloat, in rect: NSRect,
        font: NSFont, color: NSColor, quiet: NSColor, theme: Theme
    ) {
        let used = Chrome.text(title, in: NSRect(x: left, y: rect.minY, width: right - left, height: rect.height), font: font, color: color)
        // What an agent is asking beats which folder it is asking from.
        let asking = activity?.state == .blocked ? activity?.message ?? "" : ""
        let detail = asking.isEmpty ? detail : asking
        let detailX = left + used + 7
        if !detail.isEmpty, right - detailX > 24 {
            Chrome.text(
                detail,
                in: NSRect(x: detailX, y: rect.minY, width: right - detailX, height: rect.height),
                font: .systemFont(ofSize: 12),
                color: asking.isEmpty ? quiet : theme.waiting
            )
        }
    }

    // MARK: - Pointer

    /// Bookmarks are icons only, so the pointer is how you read the command.
    private func refreshTips() {
        let fresh: [(rect: NSRect, text: NSString)] = targets.compactMap { entry in
            switch entry.target {
            case let .bookmark(index): return (entry.rect, bookmarks[index].command as NSString)
            case .addBookmark: return bookmarks.isEmpty ? nil : (entry.rect, "Save a command")
            case .session, .pane:
                // The row cuts a long question short.
                guard let activity = activity(for: entry.target), !activity.message.isEmpty else { return nil }
                return (entry.rect, activity.message as NSString)
            case .workspace: return nil
            }
        }
        guard !fresh.elementsEqual(tips, by: { $0.rect == $1.rect && $0.text == $1.text }) else { return }
        removeAllToolTips()
        tips = fresh
        for tip in tips { addToolTip(tip.rect, owner: tip.text, userData: nil) }
    }

    private func target(at point: NSPoint) -> Target? {
        guard viewport.contains(point) else { return nil }
        return targets.first { $0.rect.contains(point) }?.target
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseMoved(with event: NSEvent) {
        hovered = target(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        hovered = nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard bookmarkField == nil, renameField == nil else { return }
        let limit = max(0, contentHeight - viewport.height)
        let next = min(max(0, scrollOffset - event.scrollingDeltaY), limit)
        guard next != scrollOffset else { return }
        scrollOffset = next
        hovered = nil
        needsLayout = true
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if renameField != nil { finishRename(commit: true) }

        switch target(at: convert(event.locationInWindow, from: nil)) {
        case let .workspace(index):
            if event.clickCount == 2 { beginRename(index) }
            else if event.clickCount == 1 { onHeaderClick?(index) }
        case let .session(workspace, session):
            // The second press of a double click is not another opinion.
            if event.clickCount == 1 { onSelectSession?(workspace, session) }
        case let .pane(id):
            onSelectPane?(id)
        case let .bookmark(index):
            onRunBookmark?(index)
        case .addBookmark:
            beginBookmark()
        case nil:
            break
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch target(at: point) {
        case let .workspace(index) where workspaces.indices.contains(index): showMenu(for: index, at: point)
        case let .bookmark(index): bookmarkMenu(for: index).popUp(positioning: nil, at: point, in: self)
        default: break
        }
    }

    func bookmarkMenu(for index: Int) -> NSMenu {
        let menu = NSMenu()
        let remove = NSMenuItem(title: "Remove", action: #selector(removeFromMenu(_:)), keyEquivalent: "")
        remove.target = self
        remove.tag = index
        menu.addItem(remove)
        return menu
    }

    @objc private func removeFromMenu(_ sender: NSMenuItem) { onRemoveBookmark?(sender.tag) }

    // MARK: - Workspace menu

    private func showMenu(for index: Int, at point: NSPoint) {
        let menu = NSMenu()

        let rename = NSMenuItem(title: "Rename", action: #selector(renameFromMenu(_:)), keyEquivalent: "")
        rename.target = self
        rename.tag = index
        menu.addItem(rename)

        let colours = NSMenu(title: "Colour")
        let dark = Theme.current.isDark
        for (colourIndex, name) in WorkspacePalette.names.enumerated() {
            let item = NSMenuItem(title: name, action: #selector(setColour(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index * 100 + colourIndex
            item.image = swatch(WorkspacePalette.color(colourIndex, dark: dark))
            item.state = workspaces[index].colorIndex == colourIndex ? .on : .off
            colours.addItem(item)
        }
        let colourItem = NSMenuItem(title: "Colour", action: nil, keyEquivalent: "")
        colourItem.submenu = colours
        menu.addItem(colourItem)

        menu.popUp(positioning: nil, at: point, in: self)
    }

    /// A dot in the menu, so the colours can be read without picking them.
    private func swatch(_ color: NSColor?) -> NSImage {
        let size = NSSize(width: 13, height: 13)
        let image = NSImage(size: size)
        image.lockFocus()
        if let color {
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 2.5, y: 2.5, width: 8, height: 8)).fill()
        } else {
            NSColor.secondaryLabelColor.setStroke()
            let ring = NSBezierPath(ovalIn: NSRect(x: 3, y: 3, width: 7, height: 7))
            ring.lineWidth = 1
            ring.stroke()
        }
        image.unlockFocus()
        return image
    }

    @objc private func setColour(_ sender: NSMenuItem) {
        onColor?(sender.tag / 100, sender.tag % 100)
    }

    @objc private func renameFromMenu(_ sender: NSMenuItem) {
        beginRename(sender.tag)
    }

    // MARK: - Editing in place

    private func open(_ field: InlineField) {
        field.delegate = self
        addSubview(field)
        // Place it first: a field with no size refuses to start editing.
        needsLayout = true
        layoutSubtreeIfNeeded()
        field.focus()
        needsDisplay = true
    }

    private func beginBookmark() {
        guard bookmarkField == nil else { return }
        let field = InlineField(text: "", placeholder: "Command", size: 13)
        bookmarkField = field
        open(field)
    }

    private func finishBookmark(commit: Bool) {
        guard let field = bookmarkField else { return }
        let command = field.text
        bookmarkField = nil
        field.removeFromSuperview()
        if commit, !command.isEmpty { onAddBookmark?(command) }
        endEditing()
    }

    private func beginRename(_ index: Int) {
        guard let workspace = workspaces[safe: index], let rect = rect(of: .workspace(index)) else { return }
        finishRename(commit: false)
        renaming = index
        let field = InlineField(text: workspace.name, placeholder: "", size: 12, weight: .medium)
        field.frame = rect
        renameField = field
        open(field)
    }

    private func finishRename(commit: Bool) {
        guard let field = renameField, let index = renaming else { return }
        let text = field.text
        renameField = nil
        renaming = nil
        field.removeFromSuperview()
        if commit, !text.isEmpty { onRename?(index, text) }
        endEditing()
    }

    private func endEditing() {
        needsLayout = true
        needsDisplay = true
        if bookmarkField == nil, renameField == nil { onEndEditing?() }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        finishRename(commit: true)
        finishBookmark(commit: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        finishRename(commit: false)
        finishBookmark(commit: false)
        return true
    }
}

/// A text field the shape of the row it replaces, so editing in place looks
/// like the row itself became editable.
final class InlineField: NSView {
    private let field = NSTextField()

    var delegate: NSTextFieldDelegate? {
        get { field.delegate }
        set { field.delegate = newValue }
    }

    var text: String { field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(text: String, placeholder: String, size: CGFloat, weight: NSFont.Weight = .regular) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.borderWidth = 1

        field.stringValue = text
        field.placeholderString = placeholder
        field.font = .systemFont(ofSize: size, weight: weight)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        addSubview(field)
        paint()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func focus() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    override func layout() {
        super.layout()
        // NSTextField pads its text by 2pt, so 7 lines it up with the 9 that
        // rows use and the name does not shift when editing starts.
        let height = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(
            x: 7, y: ((bounds.height - height) / 2).rounded(), width: bounds.width - 14, height: height
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        let theme = Theme.current
        field.textColor = theme.ink
        layer?.backgroundColor = theme.selected.cgColor
        layer?.borderColor = theme.focusRing.cgColor
    }
}
