import AppKit

/// The find bar, over the top-right corner of the pane it searches.
final class FindBar: NSView, NSTextFieldDelegate {
    static let size = NSSize(width: 318, height: 36)

    var onChange: ((String) -> Void)?
    var onOlder: (() -> Void)?
    var onNewer: (() -> Void)?
    var onClose: (() -> Void)?

    private let field = NSTextField()
    private let count = NSTextField(labelWithString: "")
    // Newest is at the bottom of a terminal, so a search runs upwards.
    private let older = ChromeButton(symbol: "chevron.up", label: "Older match (Return)")
    private let newer = ChromeButton(symbol: "chevron.down", label: "Newer match (⇧Return)")
    private let dismiss = ChromeButton(symbol: "xmark", label: "Close (Esc)")

    var text: String {
        get { field.stringValue }
        set { field.stringValue = newValue }
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 1

        field.placeholderString = "Find"
        field.font = .systemFont(ofSize: 13)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        count.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        count.alignment = .right

        older.onClick = { [weak self] in self?.onOlder?() }
        newer.onClick = { [weak self] in self?.onNewer?() }
        dismiss.onClick = { [weak self] in self?.onClose?() }
        for view in [field, count, older, newer, dismiss] { addSubview(view) }
        paint()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func focus() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func show(current: Int?, total: Int) {
        if field.stringValue.isEmpty { count.stringValue = "" }
        else if total < 0 { count.stringValue = "" }  // found, but not counted
        else if total == 0 { count.stringValue = "Not found" }
        else { count.stringValue = current.map { "\($0 + 1) of \(total)" } ?? "\(total)" }
    }

    override func layout() {
        super.layout()
        let button = ChromeButton.size
        var x = bounds.width - 5
        for view in [dismiss, newer, older] {
            x -= button
            view.frame = NSRect(x: x, y: (bounds.height - button) / 2, width: button, height: button)
        }
        let label = ceil(count.intrinsicContentSize.height)
        count.frame = NSRect(x: x - 82, y: ((bounds.height - label) / 2).rounded(), width: 78, height: label)
        let height = ceil(field.intrinsicContentSize.height)
        field.frame = NSRect(x: 10, y: ((bounds.height - height) / 2).rounded(), width: x - 96, height: height)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        let theme = Theme.current
        layer?.backgroundColor = theme.selected.cgColor
        layer?.borderColor = theme.focusRing.cgColor
        field.textColor = theme.ink
        count.textColor = theme.secondary
    }

    func controlTextDidChange(_ notification: Notification) { onChange?(field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { onNewer?() } else { onOlder?() }
        case #selector(NSResponder.cancelOperation(_:)): onClose?()
        default: return false
        }
        return true
    }
}
