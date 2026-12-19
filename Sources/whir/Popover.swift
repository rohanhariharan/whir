import AppKit

/// A card of frosted glass that points at the button it opens from, as macOS's
/// own do. Those are windows, though, and hang over the edge; this stays inside
/// the window, however small that is.
final class Popover: NSView {
    private static let margin: CGFloat = 8, gap: CGFloat = 1
    private static let radius: CGFloat = 12, tip = NSSize(width: 30, height: 12)

    var onClose: (() -> Void)?
    /// The size it would like. It gets less where there is less.
    var wanted: NSSize { didSet { if oldValue != wanted { needsLayout = true } } }

    private let content: NSView
    private weak var anchor: NSView?
    private let shade = Shade(), frost = NSVisualEffectView(), edge = Edge()
    /// Holds the content, inside the glass.
    private let card = FlippedView()
    private var isClosing = false
    private var monitor: Any?
    private var observer: NSObjectProtocol?

    init(_ content: NSView, size: NSSize) {
        self.content = content
        wanted = size
        super.init(frame: .zero)
        frost.material = .popover
        frost.blendingMode = .withinWindow
        // The same whether or not Whir is in front.
        frost.state = .active
        for view in [shade, frost, edge, card] { addSubview(view) }
        card.addSubview(content)
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.popover)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { stop() }

    override var isFlipped: Bool { true }

    /// Over everything in `host`, beside `anchor`, which is somewhere in it.
    func show(in host: NSView, beside anchor: NSView) {
        self.anchor = anchor
        frame = host.bounds
        autoresizingMask = [.width, .height]
        host.addSubview(self)
        layoutSubtreeIfNeeded()
        fade(from: 0, to: 1)
        // Anything outside it is pressed as if it weren't there, and closes it.
        // Keys go on to the pane, but for Escape.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            if event.type == .keyDown {
                guard event.keyCode == 53 else { return event }
                self.close()
                return nil
            }
            if !self.card.frame.contains(self.convert(event.locationInWindow, from: nil)) { self.close() }
            return event
        }
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in self?.close() }
    }

    func close() {
        guard superview != nil, !isClosing else { return }
        isClosing = true
        stop()
        onClose?()
        fade(from: 1, to: 0) { [weak self] in self?.removeFromSuperview() }
    }

    private func fade(from: CGFloat, to: CGFloat, then: @escaping () -> Void = {}) {
        alphaValue = from
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            animator().alphaValue = to
        }, completionHandler: then)
    }

    private func stop() {
        monitor.map(NSEvent.removeMonitor)
        observer.map(NotificationCenter.default.removeObserver)
        (monitor, observer) = (nil, nil)
    }

    override func layout() {
        super.layout()
        guard let anchor else { return }
        let button = convert(anchor.bounds, from: anchor)
        // The traffic lights stay in reach.
        let above = button.minY - Self.gap - Self.tip.height - Chrome.barHeight
        let below = bounds.height - button.maxY - Self.gap - Self.tip.height - Self.margin
        let goesUp = above >= wanted.height || above >= below
        let size = NSSize(
            width: max(0, min(wanted.width, bounds.width - Self.margin * 2)), height: max(0, min(wanted.height, goesUp ? above : below))
        )
        card.frame = NSRect(
            x: min(max(button.midX - size.width / 2, Self.margin), max(Self.margin, bounds.width - Self.margin - size.width)).rounded(),
            y: goesUp ? button.minY - Self.gap - Self.tip.height - size.height : button.maxY + Self.gap + Self.tip.height, width: size.width, height: size.height
        )
        content.frame = card.bounds
        // Room for the pointer, whichever side it is on.
        let whole = card.frame.insetBy(dx: 0, dy: -Self.tip.height)
        let shape = Self.shape(
            card.frame.offsetBy(dx: -whole.minX, dy: -whole.minY), pointingAt: button.midX - whole.minX, goesUp: goesUp
        )
        frost.frame = whole
        frost.maskImage = NSImage(size: whole.size, flipped: true) { _ in
            NSColor.black.setFill()
            shape.fill()
            return true
        }
        edge.frame = whole
        edge.shape = shape
        shade.frame = whole.insetBy(dx: -Shade.reach, dy: -Shade.reach)
        shade.shape = shape
    }

    /// A rounded card, in a view whose y goes down, with a pointer that curves
    /// out of its lower or upper edge.
    private static func shape(_ card: NSRect, pointingAt x: CGFloat, goesUp: Bool) -> NSBezierPath {
        let half = tip.width / 2
        let middle = min(max(x, card.minX + radius + half), max(card.minX + radius + half, card.maxX - radius - half))
        let base = goesUp ? card.maxY : card.minY, out = goesUp ? tip.height : -tip.height
        let path = NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius)
        guard card.width > (radius + half) * 2 else { return path }
        let pointer = NSBezierPath()
        // Starts a little inside, so the two are one.
        pointer.move(to: NSPoint(x: middle - half, y: base - out * 0.1))
        pointer.line(to: NSPoint(x: middle - half, y: base))
        pointer.curve(to: NSPoint(x: middle - 2.5, y: base + out - out * 0.12),
                      controlPoint1: NSPoint(x: middle - half * 0.5, y: base), controlPoint2: NSPoint(x: middle - half * 0.42, y: base + out * 0.55))
        pointer.curve(to: NSPoint(x: middle + 2.5, y: base + out - out * 0.12),
                      controlPoint1: NSPoint(x: middle - 1, y: base + out * 1.04), controlPoint2: NSPoint(x: middle + 1, y: base + out * 1.04))
        pointer.curve(to: NSPoint(x: middle + half, y: base),
                      controlPoint1: NSPoint(x: middle + half * 0.42, y: base + out * 0.55), controlPoint2: NSPoint(x: middle + half * 0.5, y: base))
        pointer.line(to: NSPoint(x: middle + half, y: base - out * 0.1))
        pointer.close()
        return NSBezierPath(cgPath: path.cgPath.union(pointer.cgPath))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isClosing else { return nil }
        let inside = superview.map { convert(point, from: $0) } ?? point
        return card.frame.contains(inside) ? super.hitTest(point) ?? card : nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        edge.needsDisplay = true
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The hairline around the glass, and a little of the theme's colour over it:
/// by itself the frost makes more of a warm grey than there is.
private final class Edge: NSView {
    var shape = NSBezierPath() { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current
        theme.pane.withAlphaComponent(0.45).setFill()
        shape.fill()
        // Half of the line falls outside, where the glass isn't.
        shape.addClip()
        shape.lineWidth = 2
        (theme.isDark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.12)).setStroke()
        shape.stroke()
    }
}

/// The shadow around the glass and not under it, where it would show through.
private final class Shade: NSView {
    static let reach: CGFloat = 40
    var shape = NSBezierPath() { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let here = shape.copy() as! NSBezierPath
        here.transform(using: AffineTransform(translationByX: Self.reach, byY: Self.reach))
        let outside = NSBezierPath(rect: bounds)
        outside.append(here)
        outside.windingRule = .evenOdd
        outside.addClip()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 22
        shadow.shadowOffset = NSSize(width: 0, height: -5)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.set()
        NSColor.black.setFill()
        here.fill()
    }
}
