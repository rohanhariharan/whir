import AppKit

/// What the window shows when every pane is closed: the name, how to open a
/// new tab, and where the bookmarks are.
final class StartView: NSView {
    var onNewTab: (() -> Void)?
    var onReopen: (() -> Void)?

    /// There is something closed to bring back.
    var canReopen = false { didSet { if oldValue != canReopen { reopen.isHidden = !canReopen; needsLayout = true } } }
    var hasBookmarks = false { didSet { if oldValue != hasBookmarks { needsDisplay = true } } }
    /// The middle of the first row of bookmarks, in here, or nil with the
    /// sidebar away.
    var bookmarksY: CGFloat? { didSet { if oldValue != bookmarksY { needsLayout = true; needsDisplay = true } } }

    private let newTab = HintRow(keys: "⌘T", words: "new tab")
    private let reopen = HintRow(keys: "⇧⌘T", words: "reopen what you closed")
    private var wordmark = NSRect.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        newTab.onClick = { [weak self] in self?.onNewTab?() }
        reopen.onClick = { [weak self] in self?.onReopen?() }
        reopen.isHidden = true
        addSubview(newTab)
        addSubview(reopen)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    /// It holds the keyboard while there is nothing to type into.
    override var acceptsFirstResponder: Bool { true }

    // MARK: - Arranging

    private static let noteFont = NSFont.systemFont(ofSize: 15)
    private var note: String { hasBookmarks ? "...or open a Bookmark" : "...or save a Bookmark" }
    /// Where the words beside the arrow start.
    private var noteOrigin: NSPoint? { bookmarksY.map { NSPoint(x: 118, y: $0 + 46) } }

    override func layout() {
        super.layout()
        let width = min(360, max(150, bounds.width * 0.31))
        let size = NSSize(width: width, height: width * Wordmark.height / Wordmark.width)
        let rows = [newTab, reopen].filter { !$0.isHidden }
        let hints = 34 + CGFloat(rows.count) * (HintRow.height + 8) - 8
        var top = (bounds.height - size.height - hints) / 2
        // In a small window the words by the arrow come down this far.
        if let noteOrigin { top = max(top, min(noteOrigin.y + 44, bounds.height - size.height - hints - 8)) }
        wordmark = NSRect(x: (bounds.width - size.width) / 2, y: top, width: size.width, height: size.height)

        // The keys end, and the words start, on one line down the middle.
        let keys = rows.map(\.keysWidth).max() ?? 0, words = rows.map(\.wordsWidth).max() ?? 0
        let left = ((bounds.width - keys - words) / 2).rounded()
        var y = wordmark.maxY + 34
        for row in rows {
            row.frame = NSRect(x: left, y: y.rounded(), width: keys + words, height: HintRow.height)
            row.keysEnd = keys
            y += HintRow.height + 8
        }
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current
        // Dim, so an empty window is a quiet one.
        theme.tertiary.withAlphaComponent(0.55).setFill()
        Wordmark.path(in: wordmark).fill()

        guard let y = bookmarksY, let origin = noteOrigin else { return }
        let text = NSAttributedString(string: note, attributes: [.font: Self.noteFont, .foregroundColor: theme.secondary])
        text.draw(at: origin)
        theme.secondary.setStroke()
        Self.arrow(from: NSPoint(x: origin.x - 8, y: origin.y + 10), to: NSPoint(x: 6, y: y)).stroke()
    }

    /// Out to the left, once around, and up to the bookmarks.
    private static func arrow(from start: NSPoint, to tip: NSPoint) -> NSBezierPath {
        let path = NSBezierPath()
        path.lineWidth = 1.75
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        // The loop, around here.
        let loop = NSPoint(x: start.x - 42, y: start.y - 8)
        path.move(to: start)
        path.curve(to: NSPoint(x: loop.x - 13, y: loop.y - 4), controlPoint1: NSPoint(x: start.x - 22, y: start.y + 8), controlPoint2: NSPoint(x: loop.x - 12, y: loop.y + 18))
        path.curve(to: NSPoint(x: loop.x + 12, y: loop.y - 3), controlPoint1: NSPoint(x: loop.x - 14, y: loop.y - 22), controlPoint2: NSPoint(x: loop.x + 12, y: loop.y - 22))
        let low = NSPoint(x: loop.x - 8, y: loop.y + 15)
        path.curve(to: low, controlPoint1: NSPoint(x: loop.x + 12, y: loop.y + 9), controlPoint2: NSPoint(x: loop.x + 3, y: loop.y + 15))
        path.curve(to: tip, controlPoint1: NSPoint(x: low.x - 28, y: low.y), controlPoint2: NSPoint(x: tip.x + 28, y: tip.y + 7))
        // The head, opening back down the way the line came in.
        for side in [CGFloat(-1), 1] {
            let angle = atan2(10, 40) + side * 0.55
            path.move(to: tip)
            path.line(to: NSPoint(x: tip.x + cos(angle) * 11, y: tip.y + sin(angle) * 11))
        }
        return path
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        subviews.forEach { $0.needsDisplay = true }
    }
}

/// "jet" in Pixelify Sans, as outlines: three letters don't need a whole font.
/// The font is under the SIL Open Font License; see App/Licenses.
enum Wordmark {
    static let width: CGFloat = 1655
    static let height: CGFloat = 645

    /// Each letter by its corners, from the baseline up.
    private static let letters: [(x: CGFloat, outlines: [[(CGFloat, CGFloat)]])] = [
        (0, [[(150, -13), (150, 77), (60, 77), (60, 190), (170, 190), (170, 100), (331, 100), (331, 456), (441, 456), (441, 77), (350, 77), (350, -13)],
                [(331, 520), (331, 633), (441, 633), (441, 520)]]),
        (502, [[(150, -12), (150, 77), (60, 77), (60, 366), (150, 366), (150, 456), (440, 456), (440, 366), (531, 366), (531, 255), (420, 255), (420, 344), (170, 344), (170, 279), (350, 279), (350, 166), (170, 166), (170, 100), (420, 100), (420, 191), (531, 191), (531, 78), (440, 78), (440, -12)]]),
        (1094, [[(240, -12), (240, 77), (150, 77), (150, 344), (60, 344), (60, 456), (150, 456), (150, 633), (259, 633), (259, 456), (531, 456), (531, 344), (259, 344), (259, 100), (511, 100), (511, 190), (621, 190), (621, 77), (531, 77), (531, -12)]]),
    ]

    /// For a view whose y goes down.
    static func path(in rect: NSRect) -> NSBezierPath {
        let scale = rect.width / width, path = NSBezierPath()
        for letter in letters {
            for outline in letter.outlines {
                for (index, corner) in outline.enumerated() {
                    let point = NSPoint(x: rect.minX + (letter.x + corner.0 - 60) * scale, y: rect.minY + (633 - corner.1) * scale)
                    if index == 0 { path.move(to: point) } else { path.line(to: point) }
                }
                path.close()
            }
        }
        return path
    }
}

/// Keys on keycaps and what they do. Pressing it does it too.
private final class HintRow: NSView {
    static let height: CGFloat = 26
    private static let cap: CGFloat = 24, gap: CGFloat = 4, space: CGFloat = 12
    private static let keyFont = NSFont.systemFont(ofSize: 13, weight: .medium), font = NSFont.systemFont(ofSize: 14)

    var onClick: (() -> Void)?
    /// Where the keys stop.
    var keysEnd: CGFloat = 0 { didSet { needsDisplay = true } }

    private let usual: String, words: String
    private var keys: [String] { Shortcuts.now(usual).map(String.init) }
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }

    init(keys: String, words: String) {
        usual = keys
        self.words = words
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(words)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var keysWidth: CGFloat { max(0, CGFloat(keys.count) * (Self.cap + Self.gap) - Self.gap) }
    var wordsWidth: CGFloat { Self.space + ceil((words as NSString).size(withAttributes: [.font: Self.font]).width) + 2 }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current
        var x = keysEnd - keysWidth
        for key in keys {
            let cap = NSRect(x: x, y: (bounds.height - Self.cap) / 2, width: Self.cap, height: Self.cap).insetBy(dx: 0.5, dy: 0.5)
            let shape = NSBezierPath(roundedRect: cap, xRadius: 6, yRadius: 6)
            (hovered ? theme.selected : theme.hover).setFill()
            shape.fill()
            theme.tertiary.withAlphaComponent(0.45).setStroke()
            shape.stroke()
            let text = NSAttributedString(string: key, attributes: [.font: Self.keyFont, .foregroundColor: theme.ink])
            let size = text.size()
            text.draw(at: NSPoint(x: cap.midX - size.width / 2, y: cap.midY - size.height / 2))
            x += Self.cap + Self.gap
        }
        Chrome.text(
            words, in: NSRect(x: keysEnd + Self.space, y: 0, width: bounds.width - keysEnd - Self.space, height: bounds.height),
            font: Self.font, color: hovered ? theme.ink : theme.secondary
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}
