import AppKit

/// Something the palette can do: go somewhere, run something, change something.
struct PaletteItem {
    var title: String
    /// Where it is or what it belongs to, in lighter text after the title.
    var detail: String = ""
    /// A program, for its icon, or an SF Symbol.
    var program: String?
    var symbol: String?
    var shortcut: String = ""
    var action: () -> Void
    /// Says something, and can't be chosen.
    var isNote = false
}

/// One box to search panes, sessions, saved commands, every menu command,
/// settings and themes. ⌘K opens it over the window; Return does the first.
final class CommandPalette: NSView, NSTextFieldDelegate {
    static let width: CGFloat = 560
    private static let rowHeight: CGFloat = 34
    private static let fieldHeight: CGFloat = 48
    private static let shown = 10

    var onClose: (() -> Void)?

    private let card = FlippedCard()
    private let field = NSTextField()
    private let list = Rows()
    private var all: [PaletteItem] = []
    private var matches: [PaletteItem] = [] { didSet { list.items = matches; selected = 0 } }
    private var selected = 0 { didSet { list.selected = selected; list.reveal(selected) } }
    /// Finds things as you type, in place of a list that is there from the
    /// start. It answers nil when it is sure there is nothing.
    typealias Search = (_ words: String, _ show: @escaping ([PaletteItem]?) -> Void) -> Void
    private let search: Search?

    init(items: [PaletteItem] = [], placeholder: String = "Go to a pane, or run a command", search: Search? = nil) {
        all = items
        self.search = search
        super.init(frame: .zero)
        wantsLayer = true
        card.wantsLayer = true
        card.layer?.cornerRadius = 12
        card.layer?.masksToBounds = false
        card.shadow = {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 30
            shadow.shadowOffset = NSSize(width: 0, height: -8)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            return shadow
        }()
        addSubview(card)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 16)
        field.placeholderString = placeholder
        field.delegate = self
        field.cell?.usesSingleLineMode = true
        field.setAccessibilityLabel("Search")
        card.addSubview(field)

        list.onChoose = { [weak self] index in self?.choose(index) }
        list.onHover = { [weak self] index in self?.selected = index }
        card.addSubview(list)
        paint()
        // Observers don't run in a class's own initializer.
        matches = all
        list.items = all
        list.selected = 0
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func focus() { window?.giveKeyboard(to: field) }

    private func paint() {
        let theme = Theme.current
        card.layer?.backgroundColor = theme.pane.cgColor
        card.layer?.borderWidth = 1
        card.layer?.borderColor = theme.selected.cgColor
        field.textColor = theme.ink
        list.needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    override func layout() {
        super.layout()
        let width = min(Self.width, bounds.width - 40)
        let rows = CGFloat(min(matches.count, Self.shown))
        let height = Self.fieldHeight + (matches.isEmpty ? 0 : rows * Self.rowHeight + 12)
        card.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: min(90, bounds.height * 0.12).rounded(), width: width, height: height)
        field.frame = NSRect(x: 18, y: (Self.fieldHeight - 22) / 2, width: width - 36, height: 22)
        list.frame = NSRect(x: 6, y: Self.fieldHeight, width: width - 12, height: max(0, height - Self.fieldHeight - 6))
    }

    // MARK: - Searching

    func controlTextDidChange(_ notification: Notification) {
        if let search {
            let words = field.stringValue
            selected = 0
            search(words) { [weak self] found in
                guard let self, self.field.stringValue == words else { return }
                let chosen = self.selected
                self.matches = found ?? [PaletteItem(title: "Not found", symbol: "magnifyingglass", action: {}, isNote: true)]
                // More panes were read: stay on the line you were on.
                if chosen < self.matches.count { self.selected = chosen }
                self.needsLayout = true
            }
            return
        }
        let query = field.stringValue.trimmingCharacters(in: .whitespaces)
        matches = query.isEmpty ? all : all
            .compactMap { item in Self.score(query, item).map { (item, $0) } }
            .enumerated()
            .sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
            .map(\.element.0)
        needsLayout = true
    }

    /// Every letter typed, in order, in the title or what follows it. Higher
    /// for the start of the title, then the start of a word, then letters
    /// close together.
    static func score(_ query: String, _ item: PaletteItem) -> Int? {
        let needle = Array(query.lowercased())
        func scored(_ text: String, bonus: Int) -> Int? {
            let hay = Array(text.lowercased())
            if text.lowercased().hasPrefix(query.lowercased()) { return 1000 + bonus - hay.count }
            var score = 0, at = 0, last = -2
            for letter in needle where letter != " " {
                guard let found = hay[at...].firstIndex(of: letter) else { return nil }
                let wordStart = found == 0 || !hay[found - 1].isLetter
                score += wordStart ? 30 : (found == last + 1 ? 15 : 1)
                last = found
                at = found + 1
            }
            return score + bonus
        }
        return [scored(item.title, bonus: 100), scored(item.title + " " + item.detail, bonus: 0)].compactMap { $0 }.max()
    }

    // MARK: - Keys

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(moveDown(_:)), #selector(insertTab(_:)):
            if !matches.isEmpty { selected = (selected + 1) % matches.count }
        case #selector(moveUp(_:)), #selector(insertBacktab(_:)):
            if !matches.isEmpty { selected = (selected - 1 + matches.count) % matches.count }
        case #selector(insertNewline(_:)):
            choose(selected)
        case #selector(cancelOperation(_:)):
            onClose?()
        default:
            return false
        }
        return true
    }

    private func choose(_ index: Int) {
        guard matches.indices.contains(index) else { return }
        let item = matches[index]
        if item.isNote { return }
        onClose?()
        // After it has gone, so what it does can take the keyboard.
        DispatchQueue.main.async { item.action() }
    }

    // MARK: - Pointer

    /// A click outside the card closes it.
    override func mouseDown(with event: NSEvent) {
        if !card.frame.contains(convert(event.locationInWindow, from: nil)) { onClose?() }
    }
}

private final class Rows: NSView {
    var items: [PaletteItem] = [] { didSet { offset = 0; needsDisplay = true } }
    var selected = 0 { didSet { needsDisplay = true } }
    var onChoose: ((Int) -> Void)?
    var onHover: ((Int) -> Void)?
    private var offset = 0
    private let height: CGFloat = 34

    override var isFlipped: Bool { true }

    private var visible: Int { max(1, Int(bounds.height / height)) }

    func reveal(_ index: Int) {
        if index < offset { offset = index }
        if index >= offset + visible { offset = index - visible + 1 }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current
        for (row, index) in (offset..<min(items.count, offset + visible)).enumerated() {
            let item = items[index]
            let rect = NSRect(x: 0, y: CGFloat(row) * height, width: bounds.width, height: height)
            if index == selected {
                theme.hover.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
            }
            let icon = NSRect(x: rect.minX + 12, y: rect.midY - 7, width: 14, height: 14)
            if let program = item.program {
                Chrome.drawProgram(program, in: icon, color: theme.secondary)
            } else {
                Chrome.draw(item.symbol ?? "command", in: icon, color: theme.secondary)
            }
            var right = rect.maxX - 12
            if !item.shortcut.isEmpty {
                let font = NSFont.systemFont(ofSize: 12)
                let width = ceil(NSAttributedString(string: item.shortcut, attributes: [.font: font]).size().width)
                Chrome.text(item.shortcut, in: NSRect(x: right - width, y: rect.minY, width: width, height: rect.height), font: font, color: theme.tertiary)
                right -= width + 14
            }
            let left = rect.minX + 38
            let used = Chrome.text(item.title, in: NSRect(x: left, y: rect.minY, width: right - left, height: rect.height),
                                   font: .systemFont(ofSize: 13), color: theme.ink)
            let after = left + used + 8
            if !item.detail.isEmpty, right - after > 30 {
                Chrome.text(item.detail, in: NSRect(x: after, y: rect.minY, width: right - after, height: rect.height),
                            font: .systemFont(ofSize: 12), color: theme.tertiary)
            }
        }
    }

    private func index(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        let index = offset + Int(point.y / height)
        return items.indices.contains(index) && bounds.contains(point) ? index : nil
    }

    override func scrollWheel(with event: NSEvent) {
        let step = event.scrollingDeltaY > 0 ? -1 : event.scrollingDeltaY < 0 ? 1 : 0
        offset = max(0, min(items.count - visible, offset + step))
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) { if let index = index(at: event), index != selected { onHover?(index) } }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if let index = index(at: event) { onChoose?(index) } }
}

private final class FlippedCard: NSView {
    override var isFlipped: Bool { true }
}
