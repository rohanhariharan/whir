import AppKit

/// A panel is the only thing that ever holds a terminal, a browser or a
/// document: one of them, one rounded surface. Splits make more; nothing is ever shown bare.
final class PanelView: NSView {
    let content: PaneContent
    /// What commands call this panel.
    let id: String
    var terminal: TerminalView? { content as? TerminalView }
    var browser: BrowserView? { content as? BrowserView }
    var reader: ReaderView? { content as? ReaderView }
    var project: ProjectView? { content as? ProjectView }
    var welcome: WelcomeView? { content as? WelcomeView }
    var gbox: GBoxPane? { content as? GBoxPane }
    /// What it is, for commands and for saying what can't be done with it.
    var kind: String {
        gbox != nil ? "gbox" : browser != nil ? "browser" : reader != nil ? "document" : project != nil ? "project" : welcome != nil ? "welcome" : "terminal"
    }
    let header = PanelHeader()
    private var findBar: FindBar?
    weak var split: SplitNodeView?

    var isFocused = false {
        didSet { updateEdge() }
    }

    init(_ content: PaneContent, id: String? = nil) {
        self.content = content
        self.id = id ?? ShortID.next("p")
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.backgroundColor = Theme.current.pane.cgColor
        layer?.borderWidth = 0

        terminal?.paneID = self.id
        content.translatesAutoresizingMaskIntoConstraints = false
        header.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        addSubview(header)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.topAnchor.constraint(equalTo: topAnchor),
            header.heightAnchor.constraint(equalToConstant: PanelHeader.height),
            content.topAnchor.constraint(equalTo: header.bottomAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        refreshHeading()
    }

    // MARK: - Heading

    /// What is in here, in a few words. A running program is its name or the
    /// title it gives itself; an idle shell is the folder it sits in.
    var heading: PanelHeader.Heading {
        func short(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
        if let browser { return .init(title: browser.title, program: "browser") }
        if let project {
            let place = project.repository?.root ?? project.folder
            return .init(title: project.title, detail: project.host.map { "\($0.name):\(place)" } ?? short(place), program: "project")
        }
        if let reader {
            let folder = short(reader.file.deletingLastPathComponent().path)
            return .init(title: reader.title, detail: reader.problem == "deleted" ? "Deleted from \(folder)" : folder, program: "document")
        }
        if let welcome { return .init(title: welcome.title, program: "welcome") }
        if let gbox { return .init(title: gbox.title, program: "gbox") }
        guard let terminal else { return .init() }
        let path = short(terminal.session.workingDirectory() ?? "")
        let title = terminal.programTitle ?? terminal.title
        return .init(title: title, detail: title == path ? "" : path, program: terminal.editor?.program ?? terminal.program ?? terminal.session.shellName)
    }

    func refreshHeading() { header.heading = heading }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) { header.isHovered = true }
    override func mouseExited(with event: NSEvent) { header.isHovered = false }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = Theme.current.pane.cgColor
        updateEdge()
        needsDisplay = true
    }

    /// Set when this session has more than one panel. Alone, a panel has the
    /// keyboard by definition and an edge would only be decoration.
    var isOneOfSeveral = false {
        didSet {
            header.isOneOfSeveral = isOneOfSeveral
            if oldValue != isOneOfSeveral { updateEdge() }
        }
    }

    private func updateEdge() {
        let marked = isFocused && isOneOfSeveral
        layer?.borderWidth = marked ? 1 : 0
        layer?.borderColor = marked ? Theme.current.focusRing.cgColor : nil
    }

    // MARK: - Find

    func showFind() {
        if let findBar { return findBar.focus() }
        let bar = FindBar(frame: .zero)
        bar.onChange = { [weak self] in self?.content.look(for: $0) }
        bar.onOlder = { [weak self] in self?.content.selectMatch(older: true) }
        bar.onNewer = { [weak self] in self?.content.selectMatch(older: false) }
        bar.onClose = { [weak self] in self?.hideFind() }
        content.onSearch = { [weak bar] in bar?.show(current: $0, total: $1) }
        addSubview(bar)
        findBar = bar
        placeFind()
        bar.focus()
    }

    /// Find these words, and go to the match with this many newer ones.
    func showFind(_ words: String, newer: Int) {
        showFind()
        findBar?.text = words
        terminal?.look(for: words, newer: newer)
    }

    func findNext(older: Bool) {
        if findBar == nil { showFind() } else { content.selectMatch(older: older) }
    }

    private func hideFind() {
        findBar?.removeFromSuperview()
        findBar = nil
        content.onSearch = nil
        content.endSearch()
        window?.giveKeyboard(to: content.keyboardTarget)
    }

    private func placeFind() {
        let width = min(FindBar.size.width, bounds.width - 16)
        findBar?.frame = NSRect(
            x: bounds.width - width - 8,
            y: bounds.height - FindBar.size.height - 8 - PanelHeader.height
                - (browser != nil || project != nil ? BrowserView.barHeight : 0),
            width: width, height: FindBar.size.height
        )
    }

    override func layout() {
        super.layout()
        placeFind()
    }

    var windowPoint: NSPoint {
        convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
    }
}

/// Two children side by side or stacked, with a gutter you can drag. It draws
/// nothing: the rounded surfaces are the panels, so nesting stays invisible.
final class SplitNodeView: NSView {
    enum Axis {
        case horizontal   // side by side
        case vertical     // stacked
    }

    let axis: Axis
    var ratio: CGFloat
    /// Where `ratio` is headed while the split opens.
    var restingRatio: CGFloat
    var first: NSView
    var second: NSView
    weak var parentSplit: SplitNodeView?

    /// The gap between the two halves. Animated on split so the seam opens
    /// rather than appearing.
    var gutter: CGFloat = SplitNodeView.restingGutter
    static let restingGutter: CGFloat = 8

    init(axis: Axis, ratio: CGFloat, first: NSView, second: NSView) {
        self.axis = axis
        self.ratio = ratio
        self.restingRatio = ratio
        self.first = first
        self.second = second
        super.init(frame: .zero)
        addSubview(first)
        addSubview(second)
        if let split = first as? SplitNodeView { split.parentSplit = self }
        if let split = second as? SplitNodeView { split.parentSplit = self }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    /// Dragging the gutter resizes the panes, not the window's position.
    override var mouseDownCanMoveWindow: Bool { false }

    var dividerRect: NSRect {
        let g = gutter
        if axis == .horizontal {
            let w = bounds.width - g
            let x = (w * ratio).rounded()
            return NSRect(x: x, y: 0, width: g, height: bounds.height)
        } else {
            let h = bounds.height - g
            let y = (h * ratio).rounded()
            return NSRect(x: 0, y: y, width: bounds.width, height: g)
        }
    }

    /// The half that has all of the space while a panel in it is expanded.
    var zoomed: NSView? {
        didSet {
            first.isHidden = zoomed != nil && zoomed !== first
            second.isHidden = zoomed != nil && zoomed !== second
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        if let zoomed { return zoomed.frame = bounds }
        let b = bounds
        let g = gutter
        if axis == .horizontal {
            let usable = max(0, b.width - g)
            let firstWidth = (usable * ratio).rounded()
            first.frame = NSRect(x: 0, y: 0, width: firstWidth, height: b.height)
            second.frame = NSRect(x: firstWidth + g, y: 0, width: usable - firstWidth, height: b.height)
        } else {
            let usable = max(0, b.height - g)
            let firstHeight = (usable * ratio).rounded()
            first.frame = NSRect(x: 0, y: 0, width: b.width, height: firstHeight)
            second.frame = NSRect(x: 0, y: firstHeight + g, width: b.width, height: usable - firstHeight)
        }
    }

    // MARK: - Dragging the divider

    private var dragStart: (origin: CGFloat, ratio: CGFloat)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if zoomed == nil, dividerRect.contains(local) { return self }
        return super.hitTest(point)
    }

    override func resetCursorRects() {
        if zoomed == nil { addCursorRect(dividerRect, cursor: axis == .horizontal ? .resizeLeftRight : .resizeUpDown) }
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        dragStart = (axis == .horizontal ? local.x : local.y, ratio)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let local = convert(event.locationInWindow, from: nil)
        let usable = axis == .horizontal
            ? max(1, bounds.width - gutter)
            : max(1, bounds.height - gutter)
        let delta = (axis == .horizontal ? local.x : local.y) - start.origin
        let next = start.ratio + delta / usable
        ratio = min(0.92, max(0.08, next))
        restingRatio = ratio
        window?.invalidateCursorRects(for: self)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
    }
}

/// Frame-rate driven easing. The ratio is a property we own, so a timer is the
/// honest way to animate it — CA can't interpolate custom layout.
enum Animator {
    /// Nonzero while panes are moving. Terminals keep their grid until it ends:
    /// resizing on every frame would send the shell a burst of SIGWINCH and
    /// leave a trail of half-drawn prompts.
    private(set) static var running = 0

    private static var waiting: [() -> Void] = []
    /// Call this once nothing is moving.
    static func whenStill(_ action: @escaping () -> Void) {
        if running == 0 { action() } else { waiting.append(action) }
    }

    static func run(
        duration: TimeInterval,
        _ step: @escaping (CGFloat) -> Void,
        completion: @escaping () -> Void = {}
    ) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            step(1)
            completion()
            return
        }

        running += 1
        let start = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { timer in
            let progress = min(1, (CACurrentMediaTime() - start) / duration)
            guard progress >= 1 else { return step(easeOut(progress)) }
            timer.invalidate()
            running -= 1
            step(1)
            completion()
            guard running == 0 else { return }
            let ready = waiting
            waiting = []
            ready.forEach { $0() }
        }
        RunLoop.main.add(timer, forMode: .common)
        step(0)
    }

    /// Quick off the mark, then a long settle with no overshoot.
    private static func easeOut(_ t: CGFloat) -> CGFloat {
        1 - pow(1 - t, 4)
    }
}
