import AppKit

/// One session: a tree of splits whose leaves are always panels. Even with one
/// panel open, that panel is a child of this view — there is no state where a
/// terminal is not in a panel.
final class Session: NSView {
    /// Its panes are listed under it in the sidebar.
    var isExpanded = false

    /// What commands call this session.
    let id = ShortID.next("s")
    private var root: NSView
    private(set) var focused: PanelView?
    /// Called when the last panel is asked to close: the tab (or the window)
    /// decides what that means.
    var onEmpty: ((_ byHand: Bool) -> Void)?
    /// A panel was closed by hand, so it can be brought back: what it was, the
    /// panel beside it, how they were split, and whether it was the first half.
    /// It is called before the panel's program is stopped.
    var onClosed: ((PanelView, _ beside: String, _ axis: SplitNodeView.Axis, _ first: Bool, _ ratio: CGFloat) -> Void)?
    /// An agent in one of the panels changed state.
    var onActivity: ((TerminalView, _ old: AgentActivity?, _ new: AgentActivity?) -> Void)?

    /// A program in one of the panels asked for a notification.
    var onNotification: ((TerminalView, _ title: String, _ body: String) -> Void)?
    var onLongCommand: ((LongCommand, TerminalView) -> Void)?

    /// Asked before closing panels by hand: it calls back if they should go.
    var askBeforeClosing: (([PanelView], @escaping () -> Void) -> Void)?

    /// Asked when a panel closes: true if it goes somewhere else instead.
    var putsAway: ((PanelView) -> Bool)?

    /// Comments on a project are ready for the agent in a pane.
    var onSendComments: ((_ text: String, _ pane: String) -> String?)?

    /// A panel wants to be in a session of its own.
    var onDetach: ((PanelView) -> Void)?

    init(frame: NSRect, panel first: PanelView) {
        root = first
        super.init(frame: frame)
        wantsLayer = true
        addSubview(first)
        focused = first
        adopt(first)
    }

    /// One that was here before.
    init(frame: NSRect, _ group: Layout.Group, agents: Bool = Preferences.reopensAgents, earlier: [String: [UInt8]] = [:]) {
        root = group.root.build(agents: agents, earlier: earlier)
        super.init(frame: frame)
        wantsLayer = true
        addSubview(root)
        let panels = allPanels()
        focused = panels.first { $0.id == group.focused } ?? panels.first
        panels.forEach(adopt)
        refreshFocus()
    }

    /// Where everything is, to come back to. Nil if there is nothing to keep.
    var arrangement: Layout.Group? {
        Layout.Node(root).map { Layout.Group(root: $0, focused: focused?.id) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        root.frame = bounds
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let focused { window?.giveKeyboard(to: focused.content.keyboardTarget) }
        refreshFocus()
    }

    // MARK: - Panels

    func allPanels() -> [PanelView] {
        var found: [PanelView] = []
        func walk(_ view: NSView) {
            if let panel = view as? PanelView { found.append(panel) }
            else if let split = view as? SplitNodeView {
                walk(split.first)
                walk(split.second)
            }
        }
        walk(root)
        return found
    }

    func focus(_ panel: PanelView) {
        if zoomed !== panel { zoomed = nil }
        focused = panel
        // A session in the background keeps its own idea of focus without
        // taking the keyboard from the one on screen.
        if !isHiddenOrHasHiddenAncestor { window?.giveKeyboard(to: panel.content.keyboardTarget) }
        refreshFocus()
    }

    /// The panel that has the whole session for now. The others keep their
    /// places, and come back when it shrinks or another is chosen.
    private(set) var zoomed: PanelView? {
        didSet {
            guard oldValue !== zoomed else { return }
            func walk(_ node: NSView) {
                guard let split = node as? SplitNodeView else { return }
                split.zoomed = zoomed.flatMap { $0.isDescendant(of: split.first) ? split.first : $0.isDescendant(of: split.second) ? split.second : nil }
                window?.invalidateCursorRects(for: split)
                walk(split.first)
                walk(split.second)
            }
            walk(root)
            oldValue?.header.isZoomed = false
            zoomed?.header.isZoomed = true
            needsLayout = true
            layoutSubtreeIfNeeded()
            settle()
        }
    }

    func toggleZoom(_ panel: PanelView) {
        guard panel.split != nil else { return }
        let next = zoomed === panel ? nil : panel
        focus(panel)
        zoomed = next
    }

    private func refreshFocus() {
        let panels = allPanels()
        for panel in panels {
            panel.isOneOfSeveral = panels.count > 1
            panel.isFocused = panel === focused
        }
    }

    /// A panel whose shell has exited closes itself, wherever it is.
    private func adopt(_ panel: PanelView) {
        panel.header.onPress = { [weak self, weak panel] in if let self, let panel, self.focused !== panel { self.focus(panel) } }
        panel.header.onAction = { [weak self, weak panel] action in
            guard let self, let panel else { return }
            switch action {
            case .splitRight: self.split(panel, axis: .horizontal)
            case .splitDown: self.split(panel, axis: .vertical)
            case .detach: self.onDetach?(panel)
            case .zoom: self.toggleZoom(panel)
            case .close:
                if let ask = self.askBeforeClosing { ask([panel]) { [weak self, weak panel] in if let panel { self?.close(panel) } } }
                else { self.close(panel) }
            }
        }
        panel.content.onExit = { [weak self, weak panel] in
            guard let self, let panel else { return }
            self.close(panel, byHand: false)
        }
        // A click moves the keyboard by itself; the session has to follow, or
        // the next split or close would act on the panel you just left.
        panel.content.onFocus = { [weak self, weak panel] in
            guard let self, let panel, self.focused !== panel else { return }
            self.focused = panel
            self.refreshFocus()
        }
        panel.terminal?.onActivity = { [weak self, weak panel] old, new in
            guard let self, let terminal = panel?.terminal else { return }
            self.onActivity?(terminal, old, new)
        }
        panel.terminal?.onNotification = { [weak self, weak panel] title, body in
            guard let self, let terminal = panel?.terminal else { return }
            self.onNotification?(terminal, title, body)
        }
        panel.terminal?.onLongCommand = { [weak self, weak panel] command in
            guard let self, let terminal = panel?.terminal else { return }
            self.onLongCommand?(command, terminal)
        }
        panel.terminal?.onOpenPage = { [weak self, weak panel] url in
            guard let self, let panel else { return }
            self.open(url, beside: panel)
        }
        panel.reader?.onOpenPage = { [weak self, weak panel] url in
            guard let self, let panel else { return }
            self.open(url, beside: panel)
        }
        panel.project?.onOpenPage = { [weak self, weak panel] url in
            guard let self, let panel else { return }
            self.open(url, beside: panel)
        }
        panel.project?.onOpenFile = { [weak self, weak panel] file in
            guard let self, let panel else { return }
            // A copy of a file from another computer is only for reading.
            if panel.project?.host != nil { self.show(file: file, beside: panel) } else { self.open(file: file, beside: panel) }
        }
        panel.project?.onSend = { [weak self] text, pane in
            // Nil is good news, so it can't stand for nobody being there too.
            guard let send = self?.onSendComments else { return "That agent isn’t here any more." }
            return send(text, pane)
        }
        panel.project?.onRun = { [weak self, weak panel] command in
            guard let self, let panel else { return }
            let terminal = TerminalView(directory: panel.content.workingDirectory)
            let room = self.room(beside: panel)
            self.split(room.panel, axis: room.axis, content: terminal)
            terminal.run(command)
        }
        // A link that asks for a window of its own gets a panel instead.
        panel.browser?.onOpen = { [weak self, weak panel] fresh in
            guard let self, let panel else { return }
            let focus = self.focused === panel
            self.split(panel, axis: panel.bounds.width > panel.bounds.height ? .horizontal : .vertical, content: fresh, focus: focus)
        }
    }

    /// A page or a document, where there is room for it.
    @discardableResult
    func open(_ url: URL, beside target: PanelView, focus: Bool = true) -> PanelView? {
        let directory = target.content.workingDirectory
        // A local address printed on another computer means that computer.
        let content: PaneContent
        if let host = target.terminal?.host, PortTunnels.isLocal(url) {
            let browser = BrowserView(url: nil, directory: directory)
            browser.load(url, on: host)
            content = browser
        } else {
            content = ReaderView.reads(url) ? ReaderView(file: url, directory: directory) : BrowserView(url: url, directory: directory)
        }
        let room = room(beside: target)
        return split(room.panel, axis: room.axis, content: content, focus: focus)
    }

    /// Show a file as it is, in a panel of its own. Asked for again, it is the
    /// same one.
    @discardableResult
    func show(file: URL, beside target: PanelView) -> PanelView? {
        if let open = allPanels().first(where: { $0.reader?.file == file }) {
            focus(open)
            return open
        }
        let room = room(beside: target)
        return split(room.panel, axis: room.axis, content: ReaderView(file: file, directory: target.content.workingDirectory))
    }

    /// Open a file the way Settings says to.
    func open(file: URL, beside target: PanelView) {
        // A name can hold anything, and keys among it would be pressed.
        let isPlain = !file.path.unicodeScalars.contains { $0.properties.generalCategory == .control }
        guard Preferences.fileOpener == .nano, isPlain else { show(file: file, beside: target); return }
        let terminal = TerminalView(directory: target.content.workingDirectory)
        terminal.editor = ("nano", file.lastPathComponent)
        let room = room(beside: target)
        split(room.panel, axis: room.axis, content: terminal)
        // In place of the shell, so leaving nano closes the panel.
        terminal.run("exec nano \(TerminalView.quoted(file.path))")
    }

    /// The project a panel is in. Asked for again, it is the same pane, as it
    /// was left unless what to compare with is given.
    @discardableResult
    func openProject(
        beside target: PanelView, axis: SplitNodeView.Axis? = nil, changesSince base: String?? = nil, focus takesFocus: Bool = true
    ) -> PanelView? {
        // A pane on another computer means the project it is in, over there.
        let host = target.terminal?.host
        let folder = host != nil ? target.terminal?.farFolder ?? "" : target.content.workingDirectory ?? NSHomeDirectory()
        if let open = allPanels().first(where: { $0.project?.host == host && $0.project?.contains(folder) == true }) {
            if let base { open.project!.compare(with: base) }
            if takesFocus { focus(open) }
            return open
        }
        let room = axis.map { (target, $0) } ?? room(beside: target)
        return split(room.0, axis: room.1, content: ProjectView(folder: folder, base: base ?? nil, host: host), focus: takesFocus)
    }

    /// The most urgent thing happening in any panel.
    var activity: AgentActivity? {
        allPanels().compactMap(\.terminal?.activity).max { $0.state < $1.state }
    }

    func markSeen() {
        for panel in allPanels() { panel.terminal?.markSeen() }
    }

    /// Point a node at the split that now holds it. Panels and splits keep that
    /// link under different names, and missing either one orphans the node: the
    /// next close would take it for the last panel and close everything.
    private func setParent(_ parent: SplitNodeView?, of node: NSView) {
        if let panel = node as? PanelView { panel.split = parent }
        else if let split = node as? SplitNodeView { split.parentSplit = parent }
    }

    private func firstPanel(in node: NSView) -> PanelView? {
        if let panel = node as? PanelView { return panel }
        guard let split = node as? SplitNodeView else { return nil }
        return firstPanel(in: split.first) ?? firstPanel(in: split.second)
    }

    /// Moving views between splits drops the keyboard on the floor. Put it back
    /// where it was, so panels can come and go around someone typing.
    private func keepingKeyboard(_ change: () -> Void) {
        let before = window?.firstResponder
        change()
        guard let window, window.firstResponder !== before else { return }
        // While a text box is edited, the responder is an editor it borrows.
        let target = ((before as? NSTextView)?.delegate as? NSView) ?? before as? NSView
        if let target, target.window === window { window.giveKeyboard(to: target) }
    }

    /// Where another panel fits best: beside this one if both halves would still
    /// be of use, else below it, else wherever there is most space.
    func room(beside target: PanelView) -> (panel: PanelView, axis: SplitNodeView.Axis) {
        let usable = NSSize(width: 480, height: 260)
        func fit(_ size: NSSize) -> SplitNodeView.Axis? {
            if size.width / 2 >= usable.width { return .horizontal }
            return size.height / 2 >= usable.height ? .vertical : nil
        }
        var sizes = settledSizes(), target = target
        // The welcome keeps its space once there is anything else to share.
        if let other = sizes.last(where: { $0.panel.welcome == nil }) {
            sizes.removeAll { $0.panel.welcome != nil }
            if target.welcome != nil { target = other.panel }
        }
        if let own = sizes.first(where: { $0.panel === target }), let axis = fit(own.size) { return (target, axis) }
        let largest = sizes.sorted { $0.size.width * $0.size.height > $1.size.width * $1.size.height }
        for (panel, size) in largest { if let axis = fit(size) { return (panel, axis) } }
        // Nothing fits well, so at least leave the one asking its space.
        guard let (panel, size) = largest.first(where: { $0.panel !== target }) ?? largest.first else { return (target, .horizontal) }
        return (panel, size.width / usable.width >= size.height / usable.height ? .horizontal : .vertical)
    }

    /// The size of each panel once everything has stopped moving.
    private func settledSizes() -> [(panel: PanelView, size: NSSize)] {
        var found: [(panel: PanelView, size: NSSize)] = []
        func walk(_ view: NSView, _ size: NSSize) {
            if let panel = view as? PanelView { found.append((panel, size)) }
            guard let split = view as? SplitNodeView else { return }
            let share = split.restingRatio
            if split.axis == .horizontal {
                walk(split.first, NSSize(width: size.width * share, height: size.height))
                walk(split.second, NSSize(width: size.width * (1 - share), height: size.height))
            } else {
                walk(split.first, NSSize(width: size.width, height: size.height * share))
                walk(split.second, NSSize(width: size.width, height: size.height * (1 - share)))
            }
        }
        walk(root, bounds.size)
        return found
    }

    // MARK: - Splitting

    /// Without `content`, a shell in the same folder, or on the same computer. Without `focus`, the
    /// keyboard stays where it is: an agent opening a panel must not catch
    /// whatever you are typing somewhere else.
    @discardableResult
    func split(
        _ target: PanelView? = nil, axis: SplitNodeView.Axis, content: PaneContent? = nil, placing panel: PanelView? = nil,
        focus takesFocus: Bool = true, inFront: Bool = false, share: CGFloat = 0.5
    ) -> PanelView? {
        guard let target = target ?? focused else { return nil }
        let fresh = panel ?? PanelView(content ?? TerminalView(directory: target.content.workingDirectory, host: target.terminal?.host, shellPath: target.terminal?.shellPath))
        zoomed = nil
        adopt(fresh)

        // The new node starts with all of the space given to the existing
        // panel and nothing to the new one, then the halves pull apart.
        var made: SplitNodeView?
        keepingKeyboard {
            let container = inFront
                ? SplitNodeView(axis: axis, ratio: 0, first: fresh, second: target)
                : SplitNodeView(axis: axis, ratio: 1, first: target, second: fresh)
            container.restingRatio = min(0.92, max(0.08, share))
            container.gutter = 0
            made = container
            if let parent = target.split {
                if parent.first === target { parent.first = container } else { parent.second = container }
                container.parentSplit = parent
                parent.addSubview(container)
                parent.needsLayout = true
                parent.layoutSubtreeIfNeeded()
            } else {
                root = container
                addSubview(container)
                container.frame = bounds
            }
        }
        let container = made!

        target.split = container
        fresh.split = container
        fresh.alphaValue = 0
        fresh.layer?.transform = CATransform3DMakeScale(0.97, 0.97, 1)

        if takesFocus { focus(fresh) } else { refreshFocus() }

        Animator.run(duration: 0.32, { [weak self, weak container, weak fresh] t in
            guard let self, let container, let fresh else { return }
            container.ratio = inFront ? container.restingRatio * t : 1 - (1 - container.restingRatio) * t
            container.gutter = SplitNodeView.restingGutter * min(1, t * 1.8)
            fresh.alphaValue = min(1, t * 2.2)
            let scale = 0.97 + 0.03 * min(1, t * 2.2)
            fresh.layer?.transform = CATransform3DMakeScale(scale, scale, 1)
            container.needsLayout = true
            container.layoutSubtreeIfNeeded()
            self.needsLayout = true
        }, completion: { [weak self] in
            self?.settle()
        })
        return fresh
    }

    /// Panes have stopped moving: let everything take its final size.
    func settle() {
        for panel in allPanels() { panel.content.settle() }
        // Nothing lays out a hidden view until it is shown, and a shell in the
        // background needs its size now.
        if isHiddenOrHasHiddenAncestor { layoutSubtreeIfNeeded() }
    }

    /// Give a panel this share of the split it is in.
    func resize(_ panel: PanelView, to share: CGFloat) -> Bool {
        guard let split = panel.split else { return false }
        split.restingRatio = split.first === panel ? share : 1 - share
        split.ratio = split.restingRatio
        split.needsLayout = true
        split.layoutSubtreeIfNeeded()
        window?.invalidateCursorRects(for: split)
        return true
    }

    // MARK: - Closing

    func close(_ target: PanelView? = nil, byHand: Bool = true) {
        guard let target = target ?? focused else { return }
        guard let split = target.split else {
            onEmpty?(byHand)
            return
        }
        // What it was and where, read before it goes.
        let first = split.first === target
        let neighbour = firstPanel(in: first ? split.second : split.first)
        let ratio = split.restingRatio, axis = split.axis
        remove(target)
        if putsAway?(target) == true { return }
        if byHand, let neighbour { onClosed?(target, neighbour.id, axis, first, ratio) }
        target.content.shutDown()
        target.content.removeFromSuperview()
    }

    /// Take a panel out, still running. The last one can't be.
    func remove(_ target: PanelView) {
        guard let split = target.split else { return }
        zoomed = nil

        let sibling = split.first === target ? split.second : split.first
        let grand = split.parentSplit

        keepingKeyboard {
            if let grand {
                if grand.first === split { grand.first = sibling } else { grand.second = sibling }
                split.removeFromSuperview()
                sibling.removeFromSuperview()
                grand.addSubview(sibling)
                setParent(grand, of: sibling)
                grand.needsLayout = true
                grand.layoutSubtreeIfNeeded()
            } else {
                split.removeFromSuperview()
                root = sibling
                sibling.removeFromSuperview()
                addSubview(sibling)
                setParent(nil, of: sibling)
                sibling.frame = bounds
            }
        }

        target.removeFromSuperview()
        target.split = nil

        // Closing the panel you are in hands the keyboard to whatever takes its
        // place. One that closes elsewhere must not move it.
        if target === focused, let next = firstPanel(in: sibling) {
            focus(next)
        } else {
            refreshFocus()
        }
    }

    /// Let go of every session in this tree.
    func tearDown() {
        for panel in allPanels() where putsAway?(panel) != true {
            panel.content.shutDown()
        }
    }

    // MARK: - Focus movement

    func focus(direction: Direction) {
        zoomed = nil
        guard let current = focused else { return }
        let origin = current.windowPoint
        let candidates = allPanels().filter { $0 !== current }

        var best: (panel: PanelView, score: CGFloat)?
        for panel in candidates {
            let point = panel.windowPoint
            let dx = point.x - origin.x
            let dy = point.y - origin.y

            let forward: CGFloat
            switch direction {
            case .left: guard dx < -4 else { continue }; forward = -dx
            case .right: guard dx > 4 else { continue }; forward = dx
            case .up: guard dy > 4 else { continue }; forward = dy
            case .down: guard dy < -4 else { continue }; forward = -dy
            }

            // Prefer the panel straight ahead: distance across the axis counts
            // against it far more than distance along it.
            let across = direction == .left || direction == .right ? abs(dy) : abs(dx)
            let score = forward + across * 4
            if best == nil || score < best!.score { best = (panel, score) }
        }

        if let best { focus(best.panel) }
    }

    enum Direction {
        case left, right, up, down
    }
}
