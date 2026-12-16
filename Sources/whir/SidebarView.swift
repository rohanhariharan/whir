import AppKit

/// A saved command: an icon in the rail that types itself into the focused pane.
struct Bookmark: Codable, Equatable {
    var name: String
    var command: String

    /// The program a bookmark runs, so it can wear that program's icon.
    var program: String {
        command.split(separator: " ").first.map(String.init) ?? command
    }
}

/// What the rail needs to know about a session: what to call it, where it is,
/// and the program for its icon.
struct TabInfo: Equatable {
    var title: String
    var detail: String
    var program: String?
}

/// One workspace in the rail: a named group of sessions.
struct WorkspaceInfo: Equatable {
    var name: String
    var colorIndex: Int
    var collapsed: Bool
    var sessions: [TabInfo]
    var selected: Int
}

/// Workspace tints. Index 0 is "no colour", which draws no dot at all.
enum WorkspacePalette {
    static let names = ["Default", "Blue", "Green", "Amber", "Red", "Violet", "Teal"]

    static func color(_ index: Int, dark: Bool) -> NSColor? {
        switch index {
        case 1: return dark ? Palette.hex(0x6aa8ff) : Palette.hex(0x2f6bb0)
        case 2: return dark ? Palette.hex(0x7fd6a8) : Palette.hex(0x2c7d5b)
        case 3: return dark ? Palette.hex(0xe3c069) : Palette.hex(0x8a6a1f)
        case 4: return dark ? Palette.hex(0xe8896a) : Palette.hex(0xa2452a)
        case 5: return dark ? Palette.hex(0xb6a4e8) : Palette.hex(0x6b53b8)
        case 6: return dark ? Palette.hex(0x7fd0d0) : Palette.hex(0x2b7575)
        default: return nil
        }
    }
}

/// The session rail. Everything lives here: workspaces as muted headers, their
/// sessions underneath. There is no tab strip and no filter — the rail is
/// short enough to read.
final class SidebarView: NSView, NSTextFieldDelegate {
    static let width: CGFloat = 220

    var workspaces: [WorkspaceInfo] = [] {
        didSet { if oldValue != workspaces { needsDisplay = true } }
    }
    var activeWorkspace = 0 {
        didSet { if oldValue != activeWorkspace { needsDisplay = true } }
    }
    var bookmarks: [Bookmark] = [] {
        didSet { if oldValue != bookmarks { needsDisplay = true } }
    }

    var onSelectSession: ((Int, Int) -> Void)?
    var onNewSession: (() -> Void)?
    var onNewWorkspace: (() -> Void)?
    var onRename: ((Int, String) -> Void)?
    var onColor: ((Int, Int) -> Void)?
    var onHeaderClick: ((Int) -> Void)?
    var onAddBookmark: ((String) -> Void)?
    var onRunBookmark: ((Int) -> Void)?

    /// Everything in the rail that answers to the pointer.
    private enum Target: Equatable {
        case bookmark(Int)
        case addBookmark
        case workspace(Int)
        case session(workspace: Int, session: Int)
    }

    private var targets: [(target: Target, rect: NSRect)] = []
    private var hovered: Target? {
        didSet { if oldValue != hovered { needsDisplay = true } }
    }

    private let newSession = ChromeButton(symbol: "plus", label: "New session (⌘T)")
    private let newWorkspace = ChromeButton(symbol: "folder.badge.plus", label: "New workspace (⇧⌘N)")

    private var renameField: NSTextField?
    private var renaming: Int?
    private var bookmarkField: NSTextField?

    private let inset: CGFloat = 10
    private let rowHeight: CGFloat = 30
    private let sectionHeight: CGFloat = 26
    private let tileHeight: CGFloat = 40
    private let tileGap: CGFloat = 6
    private let columns = 4

    private var scrollOffset: CGFloat = 0
    private var contentHeight: CGFloat = 0
    /// Tooltip owners are not retained by AppKit, so they are kept here.
    private var tips: [(rect: NSRect, text: NSString)] = []

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.current.chrome.cgColor
        newSession.onClick = { [weak self] in self?.onNewSession?() }
        newWorkspace.onClick = { [weak self] in self?.onNewWorkspace?() }
        addSubview(newSession)
        addSubview(newWorkspace)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = Theme.current.chrome.cgColor
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let size = ChromeButton.size
        let y = (Chrome.barHeight - size) / 2
        newWorkspace.frame = NSRect(x: bounds.width - inset - size, y: y, width: size, height: size)
        newSession.frame = NSRect(x: newWorkspace.frame.minX - size - 2, y: y, width: size, height: size)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.current
        theme.chrome.setFill()
        bounds.fill()

        // Scrolled rows disappear under the title bar rather than through it.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: viewport).addClip()

        targets = []
        let top = viewport.minY + 6 - scrollOffset
        var y = drawBookmarks(theme: theme, from: top)
        y = drawSessions(theme: theme, from: y + 14)
        contentHeight = y - top + 6
        refreshTips()
    }

    private var viewport: NSRect {
        NSRect(
            x: 0, y: Chrome.barHeight,
            width: bounds.width, height: max(0, bounds.height - Chrome.barHeight)
        )
    }

    private func fill(_ rect: NSRect, _ color: NSColor, radius: CGFloat = 7) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    /// Saved commands, four across, with the way to add another at the end.
    private func drawBookmarks(theme: Theme, from top: CGFloat) -> CGFloat {
        let width = bounds.width - inset * 2

        if bookmarks.isEmpty {
            let rect = NSRect(x: inset, y: top, width: width, height: rowHeight - 2)
            targets.append((.addBookmark, rect))
            guard bookmarkField == nil else { return rect.maxY }
            let hot = hovered == .addBookmark
            if hot { fill(rect, theme.hover) }
            let ink = hot ? theme.ink : theme.secondary
            Chrome.draw("plus", in: NSRect(x: rect.minX + 9, y: rect.midY - 6, width: 12, height: 12), color: ink)
            Chrome.text(
                "Save a command",
                in: NSRect(x: rect.minX + 30, y: rect.minY, width: rect.width - 38, height: rect.height),
                font: .systemFont(ofSize: 13), color: ink
            )
            return rect.maxY
        }

        let tileWidth = (width - tileGap * CGFloat(columns - 1)) / CGFloat(columns)
        func slot(_ index: Int) -> NSRect {
            NSRect(
                x: inset + CGFloat(index % columns) * (tileWidth + tileGap),
                y: top + CGFloat(index / columns) * (tileHeight + tileGap),
                width: tileWidth,
                height: tileHeight
            )
        }

        for (index, bookmark) in bookmarks.enumerated() {
            let rect = slot(index)
            let hot = hovered == .bookmark(index)
            targets.append((.bookmark(index), rect))
            fill(rect, hot ? theme.selected : theme.hover, radius: 9)
            Chrome.drawProgram(
                bookmark.program,
                in: NSRect(x: rect.midX - 10, y: rect.midY - 10, width: 20, height: 20),
                color: hot ? theme.ink : theme.secondary
            )
        }

        let add = slot(bookmarks.count)
        targets.append((.addBookmark, add))
        let hot = hovered == .addBookmark
        if hot { fill(add, theme.hover, radius: 9) }
        Chrome.draw(
            "plus",
            in: NSRect(x: add.midX - 6, y: add.midY - 6, width: 12, height: 12),
            color: hot ? theme.ink : theme.tertiary
        )
        return bookmarkField.map { max(add.maxY, $0.frame.maxY + scrollOffset) } ?? add.maxY
    }

    private func drawSessions(theme: Theme, from top: CGFloat) -> CGFloat {
        var y = top

        for (workspaceIndex, workspace) in workspaces.enumerated() {
            let header = NSRect(x: inset, y: y, width: bounds.width - inset * 2, height: sectionHeight)
            targets.append((.workspace(workspaceIndex), header))

            let hot = hovered == .workspace(workspaceIndex)
            let active = workspaceIndex == activeWorkspace
            let color = hot ? theme.ink : (active ? theme.secondary : theme.tertiary)

            var textX = header.minX + 9
            if let tint = WorkspacePalette.color(workspace.colorIndex, dark: theme.isDark) {
                tint.setFill()
                NSBezierPath(ovalIn: NSRect(x: textX, y: header.midY - 3.5, width: 7, height: 7)).fill()
                textX += 14
            }
            Chrome.text(
                workspace.name,
                in: NSRect(x: textX, y: y, width: header.maxX - textX - 24, height: sectionHeight),
                font: .systemFont(ofSize: 12, weight: .medium), color: color
            )
            // The chevron matters when there is something folded away or the
            // pointer is here to fold it; otherwise it is noise on every row.
            if hot || workspace.collapsed {
                Chrome.draw(
                    workspace.collapsed ? "chevron.right" : "chevron.down",
                    in: NSRect(x: header.maxX - 18, y: header.midY - 4.5, width: 9, height: 9),
                    color: color, weight: .semibold
                )
            }
            y += sectionHeight

            if workspace.collapsed { y += 6; continue }

            for (sessionIndex, tab) in workspace.sessions.enumerated() {
                let rect = NSRect(x: inset, y: y, width: bounds.width - inset * 2, height: rowHeight - 2)
                let target = Target.session(workspace: workspaceIndex, session: sessionIndex)
                targets.append((target, rect))
                drawRow(
                    tab, in: rect, theme: theme,
                    selected: active && sessionIndex == workspace.selected,
                    hot: hovered == target
                )
                y += rowHeight
            }
            y += 12
        }
        return y
    }

    private func drawRow(_ tab: TabInfo, in rect: NSRect, theme: Theme, selected: Bool, hot: Bool) {
        if selected { fill(rect, theme.selected) } else if hot { fill(rect, theme.hover) }

        let ink = selected || hot ? theme.ink : theme.secondary
        Chrome.drawProgram(
            tab.program,
            in: NSRect(x: rect.minX + 8, y: rect.midY - 7.5, width: 15, height: 15),
            color: ink
        )

        let left = rect.minX + 30
        let right = rect.maxX - 9
        let used = Chrome.text(
            tab.title,
            in: NSRect(x: left, y: rect.minY, width: right - left, height: rect.height),
            font: .systemFont(ofSize: 13, weight: selected ? .medium : .regular), color: ink
        )
        let detailX = left + used + 7
        if !tab.detail.isEmpty, right - detailX > 24 {
            Chrome.text(
                tab.detail,
                in: NSRect(x: detailX, y: rect.minY, width: right - detailX, height: rect.height),
                font: .systemFont(ofSize: 12), color: selected ? theme.secondary : theme.tertiary
            )
        }
    }

    // MARK: - Pointer

    /// Bookmarks are icons only, so the pointer is how you read the command.
    private func refreshTips() {
        let fresh: [(rect: NSRect, text: NSString)] = targets.compactMap { entry in
            switch entry.target {
            case let .bookmark(index): return (entry.rect, bookmarks[index].command as NSString)
            case .addBookmark: return bookmarks.isEmpty ? nil : (entry.rect, "Save a command")
            default: return nil
            }
        }
        guard !fresh.elementsEqual(tips, by: { $0.rect == $1.rect && $0.text == $1.text }) else { return }
        removeAllToolTips()
        tips = fresh
        for tip in tips { addToolTip(tip.rect, owner: tip.text, userData: nil) }
    }

    private func target(at point: NSPoint) -> Target? {
        guard viewport.contains(point) else { return nil }
        return targets.first { $0.rect.contains(point) }?.target
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseMoved(with event: NSEvent) {
        hovered = target(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        hovered = nil
    }

    override func scrollWheel(with event: NSEvent) {
        guard bookmarkField == nil, renameField == nil else { return }
        let limit = max(0, contentHeight - viewport.height)
        let next = min(max(0, scrollOffset - event.scrollingDeltaY), limit)
        guard next != scrollOffset else { return }
        scrollOffset = next
        hovered = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if renameField != nil { finishRename(commit: true) }

        switch target(at: convert(event.locationInWindow, from: nil)) {
        case let .workspace(index):
            if event.clickCount == 2 { beginRename(index) }
            else if event.clickCount == 1 { onHeaderClick?(index) }
        case let .session(workspace, session):
            onSelectSession?(workspace, session)
        case let .bookmark(index):
            onRunBookmark?(index)
        case .addBookmark:
            beginBookmark()
        case nil:
            break
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard case let .workspace(index) = target(at: point), workspaces.indices.contains(index) else { return }
        showMenu(for: index, at: point)
    }

    // MARK: - Workspace menu

    private func showMenu(for index: Int, at point: NSPoint) {
        let menu = NSMenu()

        let rename = NSMenuItem(title: "Rename", action: #selector(renameFromMenu(_:)), keyEquivalent: "")
        rename.target = self
        rename.tag = index
        menu.addItem(rename)

        let colours = NSMenu(title: "Colour")
        let dark = Theme.current.isDark
        for (colourIndex, name) in WorkspacePalette.names.enumerated() {
            let item = NSMenuItem(title: name, action: #selector(setColour(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index * 100 + colourIndex
            item.image = swatch(WorkspacePalette.color(colourIndex, dark: dark))
            item.state = workspaces[index].colorIndex == colourIndex ? .on : .off
            colours.addItem(item)
        }
        let colourItem = NSMenuItem(title: "Colour", action: nil, keyEquivalent: "")
        colourItem.submenu = colours
        menu.addItem(colourItem)

        menu.popUp(positioning: nil, at: point, in: self)
    }

    /// A dot in the menu, so the colours can be read without picking them.
    private func swatch(_ color: NSColor?) -> NSImage {
        let size = NSSize(width: 13, height: 13)
        let image = NSImage(size: size)
        image.lockFocus()
        if let color {
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 2.5, y: 2.5, width: 8, height: 8)).fill()
        } else {
            NSColor.secondaryLabelColor.setStroke()
            let ring = NSBezierPath(ovalIn: NSRect(x: 3, y: 3, width: 7, height: 7))
            ring.lineWidth = 1
            ring.stroke()
        }
        image.unlockFocus()
        return image
    }

    @objc private func setColour(_ sender: NSMenuItem) {
        onColor?(sender.tag / 100, sender.tag % 100)
    }

    @objc private func renameFromMenu(_ sender: NSMenuItem) {
        beginRename(sender.tag)
    }

    // MARK: - Editing in place

    private func makeField(in rect: NSRect, size: CGFloat) -> NSTextField {
        let theme = Theme.current
        let field = NSTextField(frame: rect)
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = theme.selected
        field.textColor = theme.ink
        field.focusRingType = .none
        field.font = .systemFont(ofSize: size)
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        return field
    }

    private func beginBookmark() {
        guard bookmarkField == nil,
              let rect = targets.first(where: { $0.target == .addBookmark })?.rect else { return }
        // With no saved commands the field replaces the row that opened it;
        // otherwise it takes a full line of its own below the grid.
        let y = bookmarks.isEmpty ? rect.midY - 10 : rect.maxY + 10
        let field = makeField(
            in: NSRect(x: inset + 6, y: y, width: bounds.width - inset * 2 - 12, height: 20), size: 13
        )
        field.placeholderString = "Command"
        addSubview(field)
        bookmarkField = field
        window?.makeFirstResponder(field)
        needsDisplay = true
    }

    private func finishBookmark() {
        guard let field = bookmarkField else { return }
        let command = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        bookmarkField = nil
        field.removeFromSuperview()
        if !command.isEmpty { onAddBookmark?(command) }
        needsDisplay = true
    }

    private func beginRename(_ index: Int) {
        guard workspaces.indices.contains(index),
              let rect = targets.first(where: { $0.target == .workspace(index) })?.rect else { return }

        finishRename(commit: false)
        renaming = index
        let field = makeField(
            in: NSRect(x: rect.minX + 7, y: rect.midY - 9, width: rect.width - 14, height: 18), size: 12
        )
        field.stringValue = workspaces[index].name
        addSubview(field)
        renameField = field
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    private func finishRename(commit: Bool) {
        guard let field = renameField, let index = renaming else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        renameField = nil
        renaming = nil
        field.removeFromSuperview()
        if commit, !text.isEmpty { onRename?(index, text) }
        needsDisplay = true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if notification.object as? NSTextField === bookmarkField {
            finishBookmark()
        } else {
            finishRename(commit: true)
        }
    }
}
