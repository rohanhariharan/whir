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

    /// The size of every icon at the foot of the sidebar.
    static let footSize: CGFloat = 13

    /// A symbol at its own size for `pointSize`, centred on `centre`. Unlike
    /// `draw`, nothing is stretched, so symbols drawn at one size all have the
    /// same weight of line.
    static func draw(_ name: String, at centre: NSPoint, pointSize: CGFloat = footSize, color: NSColor) {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return }
        let size = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        let tint = NSImage.SymbolConfiguration(paletteColors: [color])
        guard let image = base.withSymbolConfiguration(size.applying(tint)) else { return }
        let natural = image.size
        // Each symbol has its own padding, so centre what is drawn, not the box.
        let ink = inkBounds(name, image: image, pointSize: pointSize)
        image.draw(in: NSRect(
            x: half(centre.x - ink.midX), y: half(centre.y - ink.midY),
            width: natural.width, height: natural.height
        ))
    }

    /// A box with a small monitor in its corner: a box with a screen.
    static func drawScreenBox(at centre: NSPoint, color: NSColor) {
        let badge = NSRect(x: centre.x, y: centre.y, width: 11, height: 10)
        NSGraphicsContext.saveGraphicsState()
        // The box stops short of the monitor, so their lines don't cross.
        // Every view that draws this is flipped, so the corner is the lower one.
        let around = NSBezierPath(rect: NSRect(x: centre.x - 14, y: centre.y - 14, width: 28, height: 28))
        around.append(NSBezierPath(rect: badge))
        around.windingRule = .evenOdd
        around.addClip()
        draw("cube", at: NSPoint(x: centre.x - 1.5, y: centre.y - 1.5), color: color)
        NSGraphicsContext.restoreGraphicsState()
        draw("display", at: NSPoint(x: badge.midX, y: badge.midY), pointSize: 8, color: color)
    }

    /// To the nearest pixel on a Retina screen.
    private static func half(_ value: CGFloat) -> CGFloat { (value * 2).rounded() / 2 }

    private static var inks: [String: NSRect] = [:]

    /// Where a symbol's marks are inside its image, top down, as drawn.
    private static func inkBounds(_ name: String, image: NSImage, pointSize: CGFloat) -> NSRect {
        let key = "\(name) \(pointSize)"
        if let known = inks[key] { return known }
        let scale: CGFloat = 4
        let width = Int(ceil(image.size.width * scale)), height = Int(ceil(image.size.height * scale))
        var found = NSRect(origin: .zero, size: image.size)
        if width > 0, height > 0,
           let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: NSRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            NSGraphicsContext.restoreGraphicsState()
            if let data = context.data?.assumingMemoryBound(to: UInt8.self) {
                var minX = width, maxX = -1, minY = height, maxY = -1
                for row in 0..<height {
                    for column in 0..<width where data[(row * width + column) * 4 + 3] > 40 {
                        minX = min(minX, column); maxX = max(maxX, column)
                        minY = min(minY, row); maxY = max(maxY, row)
                    }
                }
                // Rows of the bitmap run from the top down here.
                if maxX >= 0 {
                    found = NSRect(x: CGFloat(minX) / scale, y: CGFloat(minY) / scale,
                                   width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
                }
            }
        }
        inks[key] = found
        return found
    }

    /// A number centred on `midY` by its digits, not by the line it sits on.
    static func number(_ string: String, x: CGFloat, midY: CGFloat, font: NSFont, color: NSColor) {
        NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
            .draw(at: NSPoint(x: x, y: half(midY - font.ascender + font.capHeight / 2)))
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
    var symbol: String { didSet { needsDisplay = true } }
    var label: String { didSet { name() } }
    /// Drawn at this size rather than fitted, as at the foot of the sidebar.
    var pointSize: CGFloat?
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
        let color = highlighted ? theme.waiting
            : !isEnabled ? theme.tertiary.withAlphaComponent(0.45)
            : hovered ? theme.ink : theme.secondary
        if let pointSize { return Chrome.draw(symbol, at: NSPoint(x: bounds.midX, y: bounds.midY), pointSize: pointSize, color: color) }
        Chrome.draw(symbol, in: bounds.insetBy(dx: 5.5, dy: 5.5), color: color)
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
