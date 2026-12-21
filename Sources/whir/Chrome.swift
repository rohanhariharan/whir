import AppKit

/// Every icon in the chrome, from one pack at one size.
///
/// SF Symbols have different intrinsic proportions — `sidebar.left` is wide,
/// `plus` is square — so "same size" means the same box, not the same point
/// size: each glyph is fitted inside a 12pt square and centred in it. That is
/// what makes a row of them read as one set.
enum Chrome {
    static let iconSize: CGFloat = 12

    /// The title bar: the traffic lights, the rail's buttons and the session's
    /// title all centre on this one line.
    static let barHeight: CGFloat = 38

    /// One line of text, centred vertically and cut with an ellipsis when it
    /// runs out of room. Returns the width it took.
    @discardableResult
    static func text(_ string: String, in rect: NSRect, font: NSFont, color: NSColor) -> CGFloat {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: string, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style,
        ])
        let size = text.size()
        let height = ceil(size.height)
        text.draw(with: NSRect(
            x: rect.minX, y: (rect.midY - height / 2).rounded(), width: rect.width, height: height
        ), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        return min(ceil(size.width), rect.width)
    }

    static func image(_ name: String, color: NSColor, weight: NSFont.Weight = .regular) -> NSImage? {
        // Not every symbol exists on every OS; fall back rather than draw
        // nothing where an icon belongs.
        let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
        guard let base else { return nil }
        let size = NSImage.SymbolConfiguration(pointSize: iconSize, weight: weight)
        let tint = NSImage.SymbolConfiguration(paletteColors: [color])
        return base.withSymbolConfiguration(size.applying(tint))
    }

    /// A program's own icon where one exists — the real `/Applications` bundle
    /// image — falling back to the symbol for that program.
    static func drawProgram(
        _ program: String?,
        in rect: NSRect,
        color: NSColor
    ) {
        guard let image = ProgramIcon.image(for: program, size: iconSize, color: color) else {
            return
        }
        let natural = image.size
        guard natural.width > 0, natural.height > 0 else { return }
        let scale = min(rect.width / natural.width, rect.height / natural.height)
        let width = natural.width * scale
        let height = natural.height * scale
        image.draw(in: NSRect(
            x: rect.midX - width / 2,
            y: rect.midY - height / 2,
            width: width,
            height: height
        ))
    }

    /// A filled symbol in two colours, so the mark inside its circle shows.
    static func drawFilled(_ name: String, in rect: NSRect, mark: NSColor, fill: NSColor) {
        let size = NSImage.SymbolConfiguration(pointSize: rect.height, weight: .semibold)
        let colors = NSImage.SymbolConfiguration(paletteColors: [mark, fill])
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(size.applying(colors))?
            .draw(in: rect)
    }

    /// Fit the glyph inside `rect`, centred, keeping its aspect ratio.
    static func draw(
        _ name: String,
        in rect: NSRect,
        color: NSColor,
        weight: NSFont.Weight = .regular
    ) {
        guard let image = image(name, color: color, weight: weight) else { return }
        let natural = image.size
        guard natural.width > 0, natural.height > 0 else { return }
        let scale = min(rect.width / natural.width, rect.height / natural.height)
        let width = natural.width * scale
        let height = natural.height * scale
        image.draw(in: NSRect(
            x: rect.midX - width / 2,
            y: rect.midY - height / 2,
            width: width,
            height: height
        ))
    }
}

/// An icon button for the title bar. It is a real view rather than a drawn rect
/// so it gets clicks there, a tooltip and an accessibility label.
final class ChromeButton: NSView {
    static let size: CGFloat = 26

    var onClick: (() -> Void)?
    /// Shown on a right-click or Control-click.
    var contextMenu: (() -> NSMenu?)?
    private let symbol: String
    private let label: String
    /// Something behind this button needs attention.
    var highlighted = false { didSet { if oldValue != highlighted { needsDisplay = true } } }
    var isEnabled = true { didSet { if oldValue != isEnabled { needsDisplay = true; setAccessibilityEnabled(isEnabled) } } }
    private var hovered = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    init(symbol: String, label: String) {
        self.symbol = symbol
        self.label = label
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        name()
        NotificationCenter.default.addObserver(self, selector: #selector(name), name: Shortcuts.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Its shortcut may have been changed.
    @objc private func name() {
        toolTip = Shortcuts.label(label)
        setAccessibilityLabel(toolTip)
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onClick?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current
        if isEnabled, hovered || pressed {
            (pressed ? theme.selected : theme.hover).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
        Chrome.draw(
            symbol,
            in: bounds.insetBy(dx: 5.5, dy: 5.5),
            color: highlighted ? theme.waiting
                : !isEnabled ? theme.tertiary.withAlphaComponent(0.45)
                : hovered ? theme.ink : theme.secondary
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func menu(for event: NSEvent) -> NSMenu? { contextMenu?() }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = contextMenu?() {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        pressed = true
    }
    override func mouseUp(with event: NSEvent) {
        pressed = false
        if isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}
