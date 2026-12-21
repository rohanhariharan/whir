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

/// Every task in the background, in the popover from the foot of the sidebar.
/// Pressing one shows it; its cross stops it, or clears it once it is over.
final class TasksList: NSView {
    static let width: CGFloat = 300
    private static let rowHeight: CGFloat = 32
    private static let padding: CGFloat = 6
    private static let most: CGFloat = 420

    var onOpen: ((String) -> Void)?
    var onEnd: ((String) -> Void)?
    var tasks: [TaskInfo] = [] { didSet { if oldValue != tasks { update() } } }

    private let scroll = NSScrollView()
    private let stack = FlippedView()
    private var rows: [String: TaskRow] = [:]

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = stack
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    var wanted: NSSize {
        NSSize(width: Self.width, height: min(CGFloat(tasks.count) * Self.rowHeight + Self.padding * 2, Self.most))
    }

    private func update() {
        for id in rows.keys where !tasks.contains(where: { $0.id == id }) { rows.removeValue(forKey: id)?.removeFromSuperview() }
        for task in tasks where rows[task.id] == nil {
            let row = TaskRow()
            let id = task.id
            row.onOpen = { [weak self] in self?.onOpen?(id) }
            row.onEnd = { [weak self] in self?.onEnd?(id) }
            rows[id] = row
            stack.addSubview(row)
        }
        for task in tasks { rows[task.id]?.task = task }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let width = bounds.width
        stack.frame = NSRect(x: 0, y: 0, width: width, height: CGFloat(tasks.count) * Self.rowHeight + Self.padding * 2)
        for (index, task) in tasks.enumerated() {
            rows[task.id]?.frame = NSRect(x: Self.padding, y: Self.padding + CGFloat(index) * Self.rowHeight, width: width - Self.padding * 2, height: Self.rowHeight)
        }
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

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
