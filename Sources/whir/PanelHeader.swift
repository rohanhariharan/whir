import AppKit

/// The top of every panel: what is in it and, while the pointer is over the
/// panel, what can be done with it.
final class PanelHeader: NSView {
    static let height: CGFloat = 34

    struct Heading: Equatable {
        var title = ""
        /// Where it is, if the title doesn't say.
        var detail = ""
        /// Whose icon to wear.
        var program: String?
    }

    enum Action: CaseIterable {
        case splitRight, splitDown, detach, zoom, close

        var symbol: String {
            switch self {
            case .splitRight: return "rectangle.split.2x1"
            case .splitDown: return "rectangle.split.1x2"
            case .detach: return "rectangle.on.rectangle"
            case .zoom: return "arrow.up.left.and.arrow.down.right"
            case .close: return "xmark"
            }
        }

        var label: String {
            switch self {
            case .splitRight: return "Split right (⌘D)"
            case .splitDown: return "Split down (⇧⌘D)"
            case .detach: return "Move to a session of its own"
            case .zoom: return "Expand (⇧⌘↩)"
            case .close: return "Close (⌘W)"
            }
        }
    }

    var onAction: ((Action) -> Void)?
    /// It was pressed, so this is the panel you mean.
    var onPress: (() -> Void)?

    var heading = Heading() {
        didSet {
            guard oldValue != heading else { return }
            needsDisplay = true
            setAccessibilityLabel(heading.title)
        }
    }

    private let buttons = Action.allCases.map { ($0, ChromeButton(symbol: $0.symbol, label: $0.label)) }
    private let shrink = ChromeButton(symbol: "arrow.down.right.and.arrow.up.left", label: "Shrink (⇧⌘↩)")

    var isHovered = false { didSet { if oldValue != isHovered { arrange() } } }
    /// Alone, a panel has nowhere to expand to and nothing to move away from.
    var isOneOfSeveral = false { didSet { if oldValue != isOneOfSeveral { arrange() } } }
    var isZoomed = false { didSet { if oldValue != isZoomed { arrange() } } }

    init() {
        super.init(frame: .zero)
        for (action, button) in buttons {
            button.onClick = { [weak self] in self?.onAction?(action) }
            addSubview(button)
        }
        shrink.onClick = { [weak self] in self?.onAction?(.zoom) }
        addSubview(shrink)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        // The buttons come and go with the pointer, which not everyone uses.
        setAccessibilityCustomActions(Action.allCases.map { action in
            NSAccessibilityCustomAction(name: action.label) { [weak self] in
                self?.onAction?(action)
                return true
            }
        })
        arrange()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    // MARK: - Layout

    private var shown: [ChromeButton] {
        let hovered = buttons.compactMap { action, button -> ChromeButton? in
            switch action {
            case .zoom: return isOneOfSeveral ? (isZoomed ? shrink : button) : nil
            case .detach: return isOneOfSeveral ? button : nil
            default: return button
            }
        }
        // Expanded, the rest are out of sight, so the way back always shows.
        return isHovered ? hovered : isZoomed ? [shrink] : []
    }

    private func arrange() {
        let shown = shown
        for view in subviews { view.isHidden = !shown.contains { $0 === view } }
        needsLayout = true
        needsDisplay = true
    }

    private var controlsWidth: CGFloat { shown.isEmpty ? 12 : CGFloat(shown.count) * (ChromeButton.size + 2) + 8 }

    override func layout() {
        super.layout()
        let size = ChromeButton.size
        var x = bounds.width - controlsWidth + 2
        for button in shown {
            button.frame = NSRect(x: x, y: (bounds.height - size) / 2, width: size, height: size)
            x += size + 2
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current, icon: CGFloat = 15
        Chrome.drawProgram(
            heading.program, in: NSRect(x: 12, y: (bounds.height - icon) / 2, width: icon, height: icon), color: theme.secondary
        )
        let left = 12 + icon + 8, width = max(0, bounds.width - left - controlsWidth)
        let used = Chrome.text(
            heading.title, in: NSRect(x: left, y: 0, width: width, height: bounds.height),
            font: .systemFont(ofSize: 12.5, weight: .medium), color: theme.ink
        )
        let rest = width - used - 8
        guard !heading.detail.isEmpty, rest > 40 else { return }
        Chrome.text(
            heading.detail, in: NSRect(x: left + used + 8, y: 0, width: rest, height: bounds.height),
            font: .systemFont(ofSize: 12.5), color: theme.tertiary
        )
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: - Pointer

    /// It drags the window itself, since a view that lets the window do it
    /// never hears about the click.
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onPress?()
        if event.clickCount == 2 { if isOneOfSeveral { onAction?(.zoom) } } else { window?.performDrag(with: event) }
    }
}
