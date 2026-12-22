import AppKit

/// A Linux VM running for agents, as the sidebar shows it.
struct BoxInfo: Equatable {
    var name: String
    /// The folder shared into it, on this Mac.
    var folder: String
    /// What it is using now, if known.
    var memory: UInt64?
    var since: Date

    /// The boxes that are running, read at most once a second.
    @MainActor static var running: [BoxInfo] {
        if Date().timeIntervalSince(read) > 1 {
            read = Date()
            known = Boxes.running().map { BoxInfo(name: $0.name, folder: $0.folder, memory: $0.used, since: $0.started) }
        }
        return known
    }
    @MainActor private static var read = Date.distantPast
    @MainActor private static var known: [BoxInfo] = []

    /// The graphical boxes that are running, here or in a window of their own.
    @MainActor static var graphical: [BoxInfo] {
        if Date().timeIntervalSince(readGraphical) > 1 {
            readGraphical = Date()
            knownGraphical = GBoxCommand.shown()
        }
        return knownGraphical
    }
    @MainActor private static var readGraphical = Date.distantPast
    @MainActor private static var knownGraphical: [BoxInfo] = []

    var note: String {
        let used = memory.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .memory) }
        return ([used, Elapsed.text(Date().timeIntervalSince(since))].compactMap { $0 }).joined(separator: " · ")
    }
}

/// A button at the foot of the sidebar that says how many of something are
/// running, then its mark: "2 ◇◇". It opens a popover with them.
final class CountButton: NSView {
    enum Mark { case box, screen, tasks }

    var onClick: (() -> Void)?
    var count = 0 { didSet { if oldValue != count { refresh() } } }
    var isOpen = false { didSet { if oldValue != isOpen { needsDisplay = true; setAccessibilityExpanded(isOpen) } } }

    private let mark: Mark
    private let name: String
    private var hovered = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    private static let markSize: CGFloat = 18

    init(_ mark: Mark, name: String, label: String) {
        self.mark = mark
        self.name = name
        super.init(frame: .zero)
        toolTip = label
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// As wide as its number and mark need.
    var width: CGFloat {
        let text = ceil(NSAttributedString(string: "\(count)", attributes: [.font: Self.font]).size().width)
        return 8 + text + 4 + Self.markSize + 8
    }

    private func refresh() {
        setAccessibilityLabel("\(count) \(name)")
        needsDisplay = true
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current
        if hovered || pressed || isOpen {
            (pressed || isOpen ? theme.selected : theme.hover).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        }
        let color = hovered || isOpen ? theme.ink : theme.secondary
        let text = "\(count)"
        let textWidth = ceil(NSAttributedString(string: text, attributes: [.font: Self.font]).size().width)
        Chrome.number(text, x: 8, midY: bounds.midY, font: Self.font, color: color)
        let place = NSRect(x: 8 + textWidth + 4, y: bounds.midY - Self.markSize / 2, width: Self.markSize, height: Self.markSize)
        let centre = NSPoint(x: place.midX, y: bounds.midY)
        switch mark {
        case .box: Chrome.draw("cube", at: centre, color: color)
        case .screen: Chrome.drawScreenBox(at: centre, color: color)
        case .tasks:
            // Two of the symbol's own diamonds, so the line matches the rest.
            Chrome.draw("rhombus", at: NSPoint(x: centre.x - 3, y: centre.y), color: color)
            Chrome.draw("rhombus", at: NSPoint(x: centre.x + 3, y: centre.y), color: color)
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

/// The running boxes, in the popover from their button: each one's name, the
/// folder it was given, and what it is using. Pressing one opens a shell in it;
/// its cross stops it.
final class BoxesList: NSView {
    static let width: CGFloat = 300
    private static let rowHeight: CGFloat = 46
    private static let padding: CGFloat = 6
    private static let most: CGFloat = 420

    /// Whether these have screens of their own.
    var graphical = false
    var onSelect: ((String) -> Void)?
    var onStop: ((String) -> Void)?
    var boxes: [BoxInfo] = [] { didSet { if oldValue != boxes { needsDisplay = true; describe() } } }
    private var hovered: Int? { didSet { if oldValue != hovered { needsDisplay = true } } }
    private var onCross = false { didSet { if oldValue != onCross { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var wanted: NSSize {
        NSSize(width: Self.width, height: min(CGFloat(boxes.count) * Self.rowHeight + Self.padding * 2, Self.most))
    }

    private func row(_ index: Int) -> NSRect {
        NSRect(x: Self.padding, y: Self.padding + CGFloat(index) * Self.rowHeight, width: bounds.width - Self.padding * 2, height: Self.rowHeight)
    }

    private func cross(_ index: Int) -> NSRect {
        let size = ChromeButton.size, rect = row(index)
        return NSRect(x: rect.maxX - size - 6, y: rect.midY - size / 2, width: size, height: size)
    }

    private func index(at point: NSPoint) -> Int? {
        boxes.indices.first { row($0).contains(point) }
    }

    /// For VoiceOver: one element per box, which opens it, and stops it as an action.
    private func describe() {
        setAccessibilityElement(false)
        setAccessibilityChildren(boxes.enumerated().map { index, box in
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel("\(box.name), \(box.folder), \(box.note)")
            element.setAccessibilityParent(self)
            element.setAccessibilityFrameInParentSpace(row(index))
            element.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Stop") { [weak self] in
                self?.onStop?(box.name)
                return true
            }])
            return element
        })
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current
        for (index, box) in boxes.enumerated() {
            let whole = row(index)
            let isHovered = index == hovered
            if isHovered {
                theme.selected.setFill()
                NSBezierPath(roundedRect: whole, xRadius: 7, yRadius: 7).fill()
            }
            let inner = whole.insetBy(dx: 8, dy: 0)
            let color = isHovered ? theme.ink : theme.secondary
            let mark = NSPoint(x: inner.minX + 7, y: inner.midY)
            if graphical { Chrome.drawScreenBox(at: mark, color: color) } else { Chrome.draw("cube", at: mark, color: color) }
            let left = inner.minX + 24
            var right = inner.maxX
            if isHovered {
                let place = cross(index)
                if onCross {
                    theme.hover.setFill()
                    NSBezierPath(roundedRect: place, xRadius: 7, yRadius: 7).fill()
                }
                Chrome.draw("xmark", at: NSPoint(x: place.midX, y: place.midY), pointSize: 11, color: onCross ? theme.ink : theme.secondary)
                right = place.minX - 4
            } else {
                let small = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                let note = box.note
                let width = ceil(NSAttributedString(string: note, attributes: [.font: small]).size().width) + 1
                Chrome.text(note, in: NSRect(x: inner.maxX - width, y: inner.minY + 6, width: width, height: 17), font: small, color: theme.tertiary)
                right = inner.maxX - width - 8
            }
            Chrome.text(box.name, in: NSRect(x: left, y: inner.minY + 6, width: max(0, right - left), height: 17), font: .systemFont(ofSize: 13, weight: .medium), color: theme.ink)
            let folder = (box.folder as NSString).abbreviatingWithTildeInPath
            Chrome.text(folder, in: NSRect(x: left, y: inner.minY + 24, width: max(0, right - left), height: 16), font: .systemFont(ofSize: 11), color: theme.secondary)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        hovered = index(at: point)
        onCross = hovered.map { cross($0).contains(point) } ?? false
    }

    override func mouseExited(with event: NSEvent) { hovered = nil; onCross = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = index(at: point), boxes.indices.contains(index) else { return }
        let name = boxes[index].name
        if cross(index).contains(point) { onStop?(name) } else { onSelect?(name) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
