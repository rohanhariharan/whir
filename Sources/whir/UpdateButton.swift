import AppKit
import Combine

/// A small round arrow at the foot of the sidebar, there only when a newer Whir
/// is. Under the pointer it opens out to say what pressing it does, and while
/// the update comes down a ring around it fills.
final class UpdateButton: NSView {
    static let size: CGFloat = 22
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)

    var onClick: (() -> Void)?
    /// Its width changed, so it needs placing again.
    var onResize: (() -> Void)?
    var version: String? { didSet { if oldValue != version { refresh() } } }
    /// The widest it may get.
    var room: CGFloat = .infinity
    var width: CGFloat { max(Self.size, min(room, Self.size + wordsWidth * openness)) }

    private var words = ""
    private var wordsWidth: CGFloat = 0
    private var stage = Updater.Stage.idle
    private var failed = false
    /// 0 is the circle, 1 is all of it.
    private var openness: CGFloat = 0
    private var turn = 0
    private var isHovered = false { didSet { if oldValue != isHovered { move(to: isHovered ? 1 : 0) } } }
    private var isPressed = false { didSet { needsDisplay = true } }
    private var watching: Set<AnyCancellable> = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        // These say so just before they change.
        for change in [Updater.shared.objectWillChange, Updates.shared.objectWillChange] {
            change.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refresh() }.store(in: &watching)
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func refresh() {
        let updater = Updater.shared
        stage = updater.stage
        failed = stage == .idle && updater.problem != nil
        isHidden = version == nil
        if isHidden { isHovered = false }
        let name = version.map { "Whir \($0)" } ?? "Whir"
        switch stage {
        case let .downloading(done): (words, toolTip) = ("Downloading \(Int(done * 100))%", name)
        case .installing: (words, toolTip) = ("Installing…", name)
        case .idle where failed: (words, toolTip) = ("Try Again", updater.problem)
        // Until its signature has been asked for, suppose that it has one.
        case .idle where Updates.shared.release.map(Updater.canInstall) ?? true: (words, toolTip) = ("Update Now", "Get \(name) and restart")
        case .idle: (words, toolTip) = ("Download Update", "Get \(name) from ptype.app")
        }
        wordsWidth = ceil(NSAttributedString(string: words, attributes: [.font: Self.font]).size().width) + 11
        setAccessibilityLabel(words)
        setAccessibilityHelp(toolTip)
        setAccessibilityEnabled(stage == .idle)
        needsDisplay = true
        onResize?()
    }

    private func move(to end: CGFloat) {
        turn += 1
        let mine = turn, start = openness
        Animator.run(duration: 0.18) { [weak self] t in
            guard let self, self.turn == mine else { return }
            self.openness = start + (end - start) * t
            self.needsDisplay = true
            self.onResize?()
        }
    }

    private func press() {
        guard stage == .idle else { return }
        onClick?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current, radius = bounds.height / 2
        // Of the ink, so the circle shows on the glass whatever the theme.
        let strength = (theme.isDark ? 0.13 : 0.09) + (isPressed && stage == .idle ? 0.09 : isHovered ? 0.04 : 0)
        theme.ink.withAlphaComponent(strength).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()

        // The arrow stays put and the words come out from beside it.
        let circle = NSRect(x: bounds.maxX - bounds.height, y: 0, width: bounds.height, height: bounds.height)
        Chrome.draw("arrow.down", in: circle.insetBy(dx: 6, dy: 6), color: failed ? theme.waiting : theme.ink, weight: .semibold)
        if openness > 0 {
            NSGraphicsContext.saveGraphicsState()
            NSRect(x: 0, y: 0, width: circle.minX, height: bounds.height).clip()
            let width = min(wordsWidth, room - bounds.height)
            Chrome.text(
                words, in: NSRect(x: circle.minX - width + 10, y: 0, width: width - 10, height: bounds.height),
                font: Self.font, color: theme.ink.withAlphaComponent(openness)
            )
            NSGraphicsContext.restoreGraphicsState()
        }

        let done: Double
        switch stage {
        case .idle: return
        case let .downloading(part): done = part
        case .installing: done = 1
        }
        let ring = NSBezierPath()
        ring.appendArc(
            withCenter: NSPoint(x: circle.midX, y: circle.midY), radius: radius - 1, startAngle: 90, endAngle: 90 - 360 * max(0.02, done), clockwise: true
        )
        ring.lineWidth = 2
        ring.lineCapStyle = .round
        theme.focusRing.setStroke()
        ring.stroke()
    }

    override var mouseDownCanMoveWindow: Bool { false }
    // Whir restarts when this is pressed, so a click that only brings the window
    // forward, before the words have shown, isn't enough.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }
    override func accessibilityPerformPress() -> Bool {
        guard stage == .idle else { return false }
        press()
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) { isPressed = true }
    override func mouseUp(with event: NSEvent) {
        isPressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { press() }
    }
}
