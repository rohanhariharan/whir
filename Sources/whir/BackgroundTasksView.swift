import AppKit

struct TaskInfo: Equatable {
    var id: String
    var title: String
    var command: String
    var time: String
    var state: BackgroundTask.State
}

extension BackgroundTask.State {
    var face: PixelWhir.Face {
        switch self {
        case .running: return .running
        case .waiting: return .waiting
        case .done: return .done
        case .failed: return .failed
        }
    }
}

/// A value that gets where it is going the way something on a spring does, and
/// can change its mind halfway without a jolt.
struct Spring {
    var value: CGFloat
    var target: CGFloat
    var velocity: CGFloat = 0
    var stiffness: CGFloat = 330
    /// Well under critical, so it goes a little too far and comes back.
    var damping: CGFloat = 19

    var isStill: Bool { abs(value - target) < 0.002 && abs(velocity) < 0.02 }

    mutating func step(_ time: CGFloat) {
        // Small steps, or a slow frame would throw it across the room.
        let count = max(1, Int((time / 0.004).rounded(.up))), slice = time / CGFloat(count)
        for _ in 0..<count {
            velocity += (stiffness * (target - value) - damping * velocity) * slice
            value += velocity * slice
        }
        if isStill { (value, velocity) = (target, 0) }
    }
}

/// The foot of the sidebar while there are tasks in the background: one button,
/// which springs open upwards to show them.
final class BackgroundTasksView: NSView {
    static let buttonHeight: CGFloat = 34
    private static let rowHeight: CGFloat = 30
    private static let padding: CGFloat = 5

    var onOpen: ((String) -> Void)?
    var onEnd: ((String) -> Void)?
    /// It has come, gone or changed size at rest, so the rest can make room.
    var onResize: (() -> Void)?

    var tasks: [TaskInfo] = [] { didSet { if oldValue != tasks { update(from: oldValue) } } }
    /// The most it may cover.
    var room: CGFloat = 300 { didSet { if oldValue != room { place() } } }

    private(set) var isOpen = false
    /// How open it is, how far up from below it has come, and a small hop for
    /// when something happens inside while it is closed.
    private var opening = Spring(value: 0, target: 0)
    private var arriving = Spring(value: 0, target: 0, stiffness: 260, damping: 20)
    private var hop = Spring(value: 0, target: 0, stiffness: 420, damping: 15)
    /// Each row follows a moment behind the one below it.
    private var rowSprings: [String: Spring] = [:]
    private var opened = Date.distantPast
    private var timer: Timer?
    private var last = CACurrentMediaTime()

    private let card = FlippedView()
    private let list = FlippedView()
    private let button = TasksButton()
    private var rows: [String: TaskRow] = [:]
    private var scroll: CGFloat = 0

    /// What the sessions above have to keep clear of.
    var restingHeight: CGFloat { tasks.isEmpty ? 0 : Self.buttonHeight + 8 }
    /// The whole height it may ever need, with space to overshoot.
    var reach: CGFloat { Self.buttonHeight + listHeight * 1.3 + 24 }

    private var contentHeight: CGFloat { CGFloat(tasks.count) * Self.rowHeight + Self.padding * 2 }
    private var listHeight: CGFloat { min(contentHeight, max(Self.rowHeight * 2, room - Self.buttonHeight)) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        card.wantsLayer = true
        card.layer?.cornerRadius = 10
        card.layer?.masksToBounds = true
        list.wantsLayer = true
        list.layer?.masksToBounds = true
        addSubview(card)
        card.addSubview(list)
        card.addSubview(button)
        button.onClick = { [weak self] in self?.toggle() }
        isHidden = true
        paint()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    /// Only the card is here; the space around it belongs to what is behind.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, card.frame.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() { card.layer?.backgroundColor = Theme.current.hover.cgColor }

    // MARK: - What it shows

    private func update(from old: [TaskInfo]) {
        let fresh = tasks.filter { task in !old.contains { $0.id == task.id } }
        for gone in old where !tasks.contains(where: { $0.id == gone.id }) {
            rows.removeValue(forKey: gone.id)?.removeFromSuperview()
            rowSprings[gone.id] = nil
        }
        for task in tasks {
            let row = rows[task.id] ?? {
                let row = TaskRow()
                row.onOpen = { [weak self] in self?.onOpen?(task.id) }
                row.onEnd = { [weak self] in self?.onEnd?(task.id) }
                rows[task.id] = row
                rowSprings[task.id] = Spring(value: 0, target: isOpen ? 1 : 0, stiffness: 300, damping: 18)
                list.addSubview(row)
                return row
            }()
            row.task = task
        }
        button.face = tasks.contains { $0.state.face == .waiting } ? .waiting
            : tasks.contains { $0.state == .running } ? .running
            : tasks.contains { $0.state.face == .failed } ? .failed : .done

        let ended = tasks.contains { task in task.state != .running && old.contains { $0.id == task.id && $0.state == .running } }
        if !isOpen, !old.isEmpty, !fresh.isEmpty || ended { hop.velocity = 130 }
        if tasks.isEmpty { setOpen(false) }
        if old.isEmpty != tasks.isEmpty || old.count != tasks.count { onResize?() }
        arriving.target = tasks.isEmpty ? 0 : 1
        if old.map(\.id) != tasks.map(\.id) || ended || arriving.target != arriving.value { animate() }
    }

    func toggle() { setOpen(!isOpen) }

    func setOpen(_ open: Bool) {
        guard isOpen != open else { return }
        isOpen = open
        opened = Date()
        button.isOpen = open
        // Opening bounces. Closing is quicker and has nowhere to bounce to.
        (opening.stiffness, opening.damping) = open ? (330, 19) : (420, 36)
        opening.target = open ? 1 : 0
        if open { scroll = max(0, contentHeight - listHeight) }
        animate()
    }

    // MARK: - Moving

    private func animate() {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            opening = Spring(value: opening.target, target: opening.target)
            arriving = Spring(value: arriving.target, target: arriving.target)
            hop = Spring(value: 0, target: 0)
            for id in rowSprings.keys { rowSprings[id] = Spring(value: isOpen ? 1 : 0, target: isOpen ? 1 : 0) }
            return place()
        }
        guard timer == nil else { return }
        last = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let now = CACurrentMediaTime(), time = min(0.05, now - self.last)
            self.last = now
            self.move(CGFloat(time))
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        place()
    }

    private func move(_ time: CGFloat) {
        opening.step(time)
        arriving.step(time)
        hop.step(time)
        let since = Date().timeIntervalSince(opened)
        for (index, task) in tasks.reversed().enumerated() {
            // From the button up, as the card reaches them.
            if !isOpen || since > Double(min(index, 10)) * 0.03 { rowSprings[task.id]?.target = isOpen ? 1 : 0 }
            rowSprings[task.id]?.step(time)
        }
        place()
        let still = opening.isStill && arriving.isStill && hop.isStill
            && rowSprings.values.allSatisfy { $0.isStill && $0.target == (isOpen ? 1 : 0) }
        guard still else { return }
        timer?.invalidate()
        timer = nil
    }

    override func layout() {
        super.layout()
        place()
    }

    private func place() {
        isHidden = arriving.value <= 0.001 && tasks.isEmpty
        guard !isHidden, bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let shown = max(0, opening.value) * listHeight
        let height = Self.buttonHeight + shown
        // The foot stays where it is: it grows up, and only up.
        let sunk = (1 - arriving.value) * (Self.buttonHeight + 12) - max(0, hop.value)
        card.frame = NSRect(x: 0, y: bounds.height - height + sunk, width: bounds.width, height: height)
        card.alphaValue = min(1, max(0, arriving.value * 1.4))
        button.frame = NSRect(x: 0, y: height - Self.buttonHeight, width: bounds.width, height: Self.buttonHeight)
        button.turn = min(1, max(0, opening.value))
        list.frame = NSRect(x: 0, y: 0, width: bounds.width, height: shown)

        scroll = min(max(0, scroll), max(0, contentHeight - listHeight))
        // Rows hang from the foot of the list, so they ride up with the card.
        var y = shown - listHeight + Self.padding - scroll + min(0, listHeight - shown)
        for task in tasks {
            let spring = rowSprings[task.id]?.value ?? 1
            rows[task.id]?.frame = NSRect(
                x: Self.padding, y: y + (1 - spring) * 16, width: bounds.width - Self.padding * 2, height: Self.rowHeight
            )
            rows[task.id]?.alphaValue = min(1, max(0, spring))
            y += Self.rowHeight
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard isOpen, contentHeight > listHeight else { return super.scrollWheel(with: event) }
        scroll -= event.scrollingDeltaY
        place()
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The button itself: the fan, its name, and which way it opens.
private final class TasksButton: NSView {
    var onClick: (() -> Void)?
    var face: PixelWhir.Face = .running { didSet { whir.face = face } }
    var isOpen = false { didSet { setAccessibilityExpanded(isOpen) } }
    /// 0 pointing up, 1 pointing down.
    var turn: CGFloat = 0 { didSet { if oldValue != turn { needsDisplay = true } } }
    private let whir = PixelWhir()
    private var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        addSubview(whir)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Background Tasks")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }

    override func layout() {
        super.layout()
        whir.frame = NSRect(x: 11, y: (bounds.height - PixelWhir.size) / 2, width: PixelWhir.size, height: PixelWhir.size)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current
        Chrome.text(
            "Background Tasks", in: NSRect(x: 35, y: 0, width: bounds.width - 62, height: bounds.height),
            font: .systemFont(ofSize: 13), color: isHovered || turn > 0.5 ? theme.ink : theme.secondary
        )
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let spin = NSAffineTransform()
        spin.translateX(by: bounds.width - 17, yBy: bounds.midY)
        spin.rotate(byDegrees: 180 * turn)
        spin.concat()
        Chrome.draw("chevron.up", in: NSRect(x: -5, y: -5, width: 10, height: 10), color: isHovered ? theme.ink : theme.tertiary, weight: .semibold)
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

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

/// One task: press it to see it, or the cross to be rid of it.
private final class TaskRow: NSView {
    var onOpen: (() -> Void)?
    var onEnd: (() -> Void)?

    var task: TaskInfo? {
        didSet {
            guard let task, oldValue != task else { return }
            whir.face = task.state.face
            let isOver = task.state == .done || task.state.face == .failed
            end.toolTip = isOver ? "Remove" : "Stop"
            end.setAccessibilityLabel(isOver ? "Remove" : "Stop")
            if case let .waiting(message) = task.state, !message.isEmpty { toolTip = "\(message)\n\(task.command)" }
            else { toolTip = task.command }
            setAccessibilityLabel([task.title, note.text].filter { !$0.isEmpty }.joined(separator: ", "))
            needsDisplay = true
        }
    }

    private let whir = PixelWhir()
    private let end = ChromeButton(symbol: "xmark", label: "Stop")
    private var isHovered = false {
        didSet {
            end.isHidden = !isHovered
            needsDisplay = true
        }
    }

    init() {
        super.init(frame: .zero)
        addSubview(whir)
        addSubview(end)
        end.isHidden = true
        end.onClick = { [weak self] in self?.onEnd?() }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        // The cross only shows under a pointer, which not everyone uses.
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Stop or remove") { [weak self] in
            self?.onEnd?()
            return true
        }])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onOpen?(); return true }

    override func layout() {
        super.layout()
        whir.frame = NSRect(x: 6, y: (bounds.height - PixelWhir.size) / 2, width: PixelWhir.size, height: PixelWhir.size)
        let size = ChromeButton.size
        end.frame = NSRect(x: bounds.width - size - 1, y: (bounds.height - size) / 2, width: size, height: size)
    }

    private var note: (text: String, color: NSColor) {
        let theme = Theme.current
        switch task?.state {
        case let .waiting(message): return (message.isEmpty ? "Needs you" : message, theme.waiting)
        case let .failed(code?): return ("exit \(code)", theme.failed)
        case .failed(nil): return ("stopped", theme.failed)
        default: return (task?.time ?? "", theme.tertiary)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let task else { return }
        let theme = Theme.current, left: CGFloat = 30
        if isHovered {
            theme.selected.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 7, yRadius: 7).fill()
        }
        let small = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        var right = bounds.width - 7
        if isHovered {
            right = end.frame.minX - 4
        } else {
            // A question gets half the row; a time gets what it needs.
            let wide = ceil(NSAttributedString(string: note.text, attributes: [.font: small]).size().width) + 1
            let width = min(wide, (bounds.width - left) / 2)
            Chrome.text(note.text, in: NSRect(x: right - width, y: 0, width: width, height: bounds.height), font: small, color: note.color)
            right -= width + 8
        }
        Chrome.text(
            task.title, in: NSRect(x: left, y: 0, width: max(0, right - left), height: bounds.height),
            font: .systemFont(ofSize: 13), color: isHovered ? theme.ink : theme.secondary
        )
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

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?() }
    }
}
