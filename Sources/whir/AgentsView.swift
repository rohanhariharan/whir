import AppKit

/// One agent for the Agents list: a terminal whose program says what it is up
/// to, or is a coding agent Whir knows.
struct AgentInfo: Equatable {
    /// The pane it runs in.
    var id: String
    var program: String
    var name: String
    var folder: String
    var activity: AgentActivity?
    var since: Date

    var state: AgentState { activity?.state ?? .idle }

    /// How much it needs you. Not the order of `AgentState`, where working
    /// outranks finished: here, finished means there is something to look at.
    static func rank(_ state: AgentState) -> Int {
        switch state {
        case .blocked: return 4
        case .error: return 3
        case .done: return 2
        case .working: return 1
        case .idle: return 0
        }
    }

    /// The state that needs you most, for the button.
    static func most(_ agents: [AgentInfo]) -> AgentState? {
        agents.map(\.state).max { rank($0) < rank($1) }
    }

    /// What to read under its name: what it is asking or doing, and for how long.
    var note: String {
        let message = activity?.message ?? ""
        let words: String
        switch state {
        case .blocked: words = message.isEmpty ? "Needs you" : message
        case .error: words = message.isEmpty ? "Failed" : message
        case .done: words = message.isEmpty ? "Finished" : message
        case .working: words = message.isEmpty ? "Working" : message
        case .idle: return "Idle"
        }
        return words + " · " + Elapsed.text(Date().timeIntervalSince(since))
    }

    /// Who needs you first: asking, then failed, finished, working and idle.
    /// Of those asking, the one that has waited longest.
    static func order(_ a: AgentInfo, _ b: AgentInfo) -> Bool {
        if a.state != b.state { return rank(a.state) > rank(b.state) }
        return a.since < b.since
    }
}

enum Elapsed {
    static func text(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        switch seconds {
        case ..<60: return "\(seconds)s"
        case ..<3600: return "\(seconds / 60)m"
        case ..<86400: return "\(seconds / 3600)h \(seconds / 60 % 60)m"
        default: return "\(seconds / 86400)d \(seconds / 3600 % 24)h"
        }
    }
}

/// The button at the foot of the sidebar. Its icon is the most urgent state of
/// any agent, so it says at a glance whether anything needs you.
final class AgentsButton: NSView {
    static let label = "Agents (⇧⌘I)"

    var onClick: (() -> Void)?
    var state: AgentState? { didSet { if oldValue != state { refresh() } } }
    var isOpen = false { didSet { if oldValue != isOpen { needsDisplay = true; setAccessibilityExpanded(isOpen) } } }

    private let dots = WorkingDots(frame: .zero)
    private var hovered = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = Shortcuts.label(Self.label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Agents")
        dots.isHidden = true
        addSubview(dots)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }

    private func refresh() {
        dots.isHidden = state != .working
        setAccessibilityValue(state.map(Self.spoken) ?? "")
        needsDisplay = true
    }

    private static func spoken(_ state: AgentState) -> String {
        switch state {
        case .blocked: return "One needs you"
        case .error: return "One failed"
        case .done: return "One finished"
        case .working: return "Working"
        case .idle: return ""
        }
    }

    override func layout() {
        super.layout()
        let size = WorkingDots.size
        dots.frame = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current
        if hovered || pressed || isOpen {
            (pressed || isOpen ? theme.selected : theme.hover).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
        dots.color = hovered ? theme.ink : theme.secondary
        let mark = NSRect(x: bounds.midX - 7, y: bounds.midY - 7, width: 14, height: 14)
        if !AgentMark.draw(state ?? .idle, in: mark, theme: theme) {
            Chrome.draw("square.on.square", at: NSPoint(x: bounds.midX, y: bounds.midY), color: hovered ? theme.ink : theme.secondary)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

/// The marks the sidebar uses for an agent's state.
enum AgentMark {
    /// Returns false when the state has no mark of its own: idle has none, and
    /// working is shown by moving dots instead.
    @discardableResult
    static func draw(_ state: AgentState, in rect: NSRect, theme: Theme) -> Bool {
        switch state {
        case .blocked: Chrome.drawFilled("exclamationmark.circle.fill", in: rect, mark: theme.chrome, fill: theme.waiting)
        case .done: Chrome.drawFilled("checkmark.circle.fill", in: rect, mark: theme.chrome, fill: theme.finished)
        case .error: Chrome.drawFilled("xmark.circle.fill", in: rect, mark: theme.chrome, fill: theme.failed)
        case .working: return true
        case .idle: return false
        }
        return true
    }
}

/// Every agent in the window, the ones that need you first. Pressing one goes
/// to its pane.
final class AgentsList: NSView {
    static let width: CGFloat = 320
    private static let rowHeight: CGFloat = 46
    private static let padding: CGFloat = 6
    private static let most: CGFloat = 440

    var onSelect: ((String) -> Void)?
    var agents: [AgentInfo] = [] { didSet { if oldValue != agents { update() } } }

    private let scroll = NSScrollView()
    private let stack = FlippedList()
    private let empty = NSTextField(wrappingLabelWithString: "No agents are running. Start Claude Code, OpenCode or another agent in a pane, and it shows up here.")

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        // It would leave room for a title bar that isn't over it.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = stack
        addSubview(scroll)
        empty.font = .systemFont(ofSize: 12)
        empty.textColor = .secondaryLabelColor
        addSubview(empty)
        update()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// The size it wants for what it shows.
    var wanted: NSSize {
        if agents.isEmpty {
            let text = empty.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: Self.width - 32, height: 1000))
            return NSSize(width: Self.width, height: ceil(text.height) + 28)
        }
        let height = CGFloat(agents.count) * Self.rowHeight + Self.padding * 2
        return NSSize(width: Self.width, height: min(height, Self.most))
    }

    private func update() {
        empty.isHidden = !agents.isEmpty
        scroll.isHidden = agents.isEmpty
        var rows = stack.subviews.compactMap { $0 as? AgentRow }
        while rows.count > agents.count { rows.removeLast().removeFromSuperview() }
        while rows.count < agents.count {
            let row = AgentRow()
            row.onClick = { [weak self, weak row] in
                guard let id = row?.agent?.id else { return }
                self?.onSelect?(id)
            }
            stack.addSubview(row)
            rows.append(row)
        }
        for (row, agent) in zip(rows, agents) { row.agent = agent }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        empty.frame = bounds.insetBy(dx: 16, dy: 14)
        let width = bounds.width
        stack.frame = NSRect(x: 0, y: 0, width: width, height: CGFloat(agents.count) * Self.rowHeight + Self.padding * 2)
        for (index, row) in stack.subviews.enumerated() {
            row.frame = NSRect(x: Self.padding, y: Self.padding + CGFloat(index) * Self.rowHeight, width: width - Self.padding * 2, height: Self.rowHeight)
        }
    }
}

private final class FlippedList: NSView {
    override var isFlipped: Bool { true }
}

private final class AgentRow: NSView {
    var onClick: (() -> Void)?
    var agent: AgentInfo? {
        didSet {
            guard oldValue != agent else { return }
            dots.isHidden = agent?.state != .working
            toolTip = agent.flatMap { $0.activity?.message.isEmpty == false ? $0.activity!.message : nil }
            setAccessibilityLabel(agent.map { "\($0.name), \($0.folder), \($0.note)" })
            needsDisplay = true
        }
    }

    private let dots = WorkingDots(frame: .zero)
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        dots.isHidden = true
        addSubview(dots)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }

    private var markRect: NSRect { NSRect(x: bounds.maxX - 26, y: bounds.midY - 7.5, width: 15, height: 15) }

    override func layout() {
        super.layout()
        let size = WorkingDots.size, mark = markRect
        dots.frame = NSRect(x: mark.midX - size.width / 2, y: mark.midY - size.height / 2, width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let agent else { return }
        let theme = Theme.current
        if hovered {
            theme.hoverGlass.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        dots.color = theme.ink

        // Its logo, as the welcome shows it, or the icon the sidebar would use.
        let logo = NSRect(x: 10, y: bounds.midY - 11, width: 22, height: 22)
        if let image = ProgramIcon.logo(of: agent.program) {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: logo, xRadius: 5, yRadius: 5).addClip()
            image.draw(in: logo)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            Chrome.drawProgram(agent.program, in: logo.insetBy(dx: 3, dy: 3), color: theme.ink)
        }

        let left: CGFloat = 42, right = markRect.minX - 8
        let top = NSRect(x: left, y: 6, width: right - left, height: 18)
        let used = Chrome.text(agent.name, in: top, font: .systemFont(ofSize: 13, weight: .medium), color: theme.ink)
        if !agent.folder.isEmpty, right - (left + used + 6) > 24 {
            Chrome.text(agent.folder, in: NSRect(x: left + used + 6, y: top.minY, width: right - left - used - 6, height: top.height),
                        font: .systemFont(ofSize: 12), color: theme.tertiary)
        }
        let color: NSColor
        switch agent.state {
        case .blocked: color = theme.waiting
        case .error: color = theme.failed
        default: color = theme.secondary
        }
        Chrome.text(agent.note, in: NSRect(x: left, y: 24, width: right - left, height: 16),
                    font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular), color: color)

        AgentMark.draw(agent.state, in: markRect, theme: theme)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}
