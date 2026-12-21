import AppKit

/// What is new in the version that just opened, over the window it opened in.
/// The version is the heading; each change can end with the commit it came
/// from, which opens on GitHub.
@MainActor
final class ChangesSheet: NSObject {
    private static let commits = "https://github.com/rohanhariharan/whir/commit/"
    private static var open: ChangesSheet?

    private let panel: NSWindow

    static func show(_ changes: Updater.Changes, over window: NSWindow) {
        guard open == nil else { return }
        let sheet = ChangesSheet(changes)
        open = sheet
        window.beginSheet(sheet.panel) { _ in open = nil }
    }

    private init(_ changes: Updater.Changes) {
        let theme = Theme.current, width: CGFloat = 560, inset: CGFloat = 28
        panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 200), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.backgroundColor = theme.pane
        panel.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)

        let heading = NSTextField(labelWithAttributedString: Self.heading(changes, theme))
        let rule = NSBox()
        rule.boxType = .custom
        rule.borderWidth = 0
        rule.fillColor = theme.ink.withAlphaComponent(0.12)

        let list = NSTextView()
        list.isEditable = false
        list.isSelectable = true
        list.drawsBackground = false
        list.textContainerInset = .zero
        list.textContainer?.lineFragmentPadding = 0
        list.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
        list.textStorage?.setAttributedString(Self.list(changes.lines, theme))
        let textWidth = width - inset * 2
        list.frame = NSRect(x: 0, y: 0, width: textWidth, height: 10)
        list.textContainer?.containerSize = NSSize(width: textWidth, height: .greatestFiniteMagnitude)
        list.layoutManager?.ensureLayout(for: list.textContainer!)
        let textHeight = ceil(list.layoutManager?.usedRect(for: list.textContainer!).height ?? 0)
        list.frame.size.height = textHeight

        let scroll = NSScrollView()
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let done = NSButton(title: "OK", target: nil, action: nil)
        done.bezelStyle = .push
        done.keyEquivalent = "\r"
        done.controlSize = .large

        // Laid out top down: heading, rule, the list, then the button.
        let headingHeight = ceil(heading.intrinsicContentSize.height)
        let listHeight = min(textHeight, 420)
        let height = inset + 8 + headingHeight + 14 + 1 + 18 + listHeight + 24 + 32 + inset
        panel.setContentSize(NSSize(width: width, height: height))
        var y = height - inset - 8 - headingHeight
        heading.frame = NSRect(x: inset, y: y, width: textWidth, height: headingHeight)
        y -= 14 + 1
        rule.frame = NSRect(x: inset, y: y, width: textWidth, height: 1)
        y -= 18 + listHeight
        scroll.frame = NSRect(x: inset, y: y, width: textWidth, height: listHeight)
        let buttonWidth = max(84, done.intrinsicContentSize.width + 24)
        done.frame = NSRect(x: width - inset - buttonWidth, y: inset, width: buttonWidth, height: 32)
        for view in [heading, rule, scroll, done] as [NSView] { panel.contentView?.addSubview(view) }

        done.target = self
        done.action = #selector(close)
        panel.initialFirstResponder = done
    }

    @objc private func close() { panel.sheetParent?.endSheet(panel) }

    /// "Whir 0.7", the size of a heading, and the day it came out.
    private static func heading(_ changes: Updater.Changes, _ theme: Theme) -> NSAttributedString {
        let big = NSFont.systemFont(ofSize: 26, weight: .bold)
        let text = NSMutableAttributedString(string: "Whir ", attributes: [.font: big, .foregroundColor: theme.ink])
        text.append(NSAttributedString(string: changes.version, attributes: [.font: big, .foregroundColor: NSColor.controlAccentColor]))
        if let day = day(changes.date) {
            text.append(NSAttributedString(string: "   " + day, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: theme.secondary]))
        }
        return text
    }

    private static func day(_ date: String) -> String? {
        let reading = DateFormatter()
        reading.locale = Locale(identifier: "en_US_POSIX")
        reading.dateFormat = "yyyy-MM-dd"
        guard let parsed = reading.date(from: date) else { return nil }
        let writing = DateFormatter()
        writing.dateStyle = .long
        writing.timeStyle = .none
        return writing.string(from: parsed)
    }

    /// One change to a line, wrapped lines lined up after the bullet.
    private static func list(_ lines: [String], _ theme: Theme) -> NSAttributedString {
        let body = NSFont.systemFont(ofSize: 13)
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .left, location: 16)]
        style.headIndent = 16
        style.lineSpacing = 2
        style.paragraphSpacing = 7
        let text = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
            let (words, commit) = Updater.Changes.split(line)
            text.append(NSAttributedString(string: "•\t", attributes: [.font: body, .foregroundColor: theme.tertiary, .paragraphStyle: style]))
            text.append(NSAttributedString(string: words, attributes: [.font: body, .foregroundColor: theme.ink, .paragraphStyle: style]))
            if let commit, let link = URL(string: commits + commit) {
                let code = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                text.append(NSAttributedString(string: " (", attributes: [.font: body, .foregroundColor: theme.secondary, .paragraphStyle: style]))
                text.append(NSAttributedString(string: String(commit.prefix(7)), attributes: [.font: code, .link: link, .paragraphStyle: style]))
                text.append(NSAttributedString(string: ")", attributes: [.font: body, .foregroundColor: theme.secondary, .paragraphStyle: style]))
            }
            if index < lines.count - 1 { text.append(NSAttributedString(string: "\n", attributes: [.font: body, .paragraphStyle: style])) }
        }
        return text
    }
}
