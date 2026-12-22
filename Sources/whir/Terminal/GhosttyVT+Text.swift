#if canImport(AppKit)
import AppKit
#else
import Foundation
#endif
import GhosttyVt

/// Getting around the history, and text in and out.
extension GhosttyVT {
    // MARK: - Scrolling

    struct Scroll: Equatable {
        var total = 0
        var offset = 0
        var visible = 0

        var isAtBottom: Bool { offset + visible >= total }
    }

    var scroll: Scroll {
        var bar = GhosttyTerminalScrollbar()
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBAR, &bar) == GHOSTTY_SUCCESS
        else { return Scroll() }
        return Scroll(total: Int(bar.total), offset: Int(bar.offset), visible: Int(bar.len))
    }

    /// Negative rows go back in time.
    func scroll(rows: Int) {
        var target = GhosttyTerminalScrollViewport()
        target.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA
        target.value.delta = rows
        ghostty_terminal_scroll_viewport(terminal, target)
    }

    func scrollToTop() {
        var target = GhosttyTerminalScrollViewport()
        target.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_TOP
        ghostty_terminal_scroll_viewport(terminal, target)
    }

    func scrollToBottom() {
        var target = GhosttyTerminalScrollViewport()
        target.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_BOTTOM
        ghostty_terminal_scroll_viewport(terminal, target)
    }

    // MARK: - What the program asked for

    /// The program wants clicks for itself.
    var tracksMouse: Bool {
        var value = false
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, &value)
        return value
    }

    var isFullScreen: Bool {
        var screen = GHOSTTY_TERMINAL_SCREEN_PRIMARY
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen)
        return screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE
    }

    /// In a full-screen program with no mouse support, such as `less`, the wheel
    /// presses the arrow keys instead.
    var wheelSendsArrows: Bool {
        var mode = GhosttyTerminalModeConfig()
        mode.mode = ghostty_mode_new(1007, false)
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &mode) == GHOSTTY_SUCCESS else { return false }
        return isFullScreen && mode.value
    }

    // MARK: - Copy

    var hasSelection: Bool {
        var selection = GhosttySelection()
        return ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SELECTION, &selection) == GHOSTTY_SUCCESS
    }

    func clearSelection() { terminal?.select(nil) }

    func selectAll() {
        var selection = GhosttySelection()
        if ghostty_terminal_select_all(terminal, &selection) == GHOSTTY_SUCCESS { terminal?.select(selection) }
    }

    /// The selected text, with lines the terminal wrapped joined back together.
    var selectedText: String? {
        var selection = GhosttySelection()
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SELECTION, &selection) == GHOSTTY_SUCCESS
        else { return nil }
        return plainText(of: selection)
    }

    func plainText(of selection: GhosttySelection) -> String? {
        guard let terminal else { return nil }
        var selection = selection
        var formatter: GhosttyFormatter?
        guard ghostty_formatter_terminal_new(nil, &formatter, terminal) == GHOSTTY_SUCCESS, let formatter
        else { return nil }
        defer { ghostty_formatter_free(formatter) }

        var yes = true
        ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &yes)
        ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_TRIM, &yes)
        ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection)

        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_formatter_format_alloc(formatter, nil, &bytes, &count) == GHOSTTY_SUCCESS, let bytes
        else { return nil }
        defer { ghostty_free(nil, bytes, count) }
        return Self.withoutPlaceholders(String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self))
    }

    /// Cells that stand in for pieces of an image are blank to a reader.
    private static func withoutPlaceholders(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value == placeholder }) else { return text }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            guard line.unicodeScalars.contains(where: { $0.value == placeholder }) else { return String(line) }
            var line = String(line.map { $0.unicodeScalars.first?.value == placeholder ? " " : $0 })
            while line.last == " " { line.removeLast() }
            return line
        }.joined(separator: "\n")
    }

    // MARK: - Paste

    enum PasteResult {
        case done
        /// The text could run something by itself. Ask first.
        case needsConfirmation
        case failed
    }

    /// Hand text to the program the way it asked to receive it.
    func paste(_ text: String, fromClipboard: Bool, confirmed: Bool) -> PasteResult {
        guard let terminal, !text.isEmpty else { return .failed }
        let bytes = Array(text.utf8)
        let type = Array("text/plain".utf8)

        return bytes.withUnsafeBufferPointer { content in
            type.withUnsafeBufferPointer { type in
                withUnsafePointer(to: content) { contentPointer in
                    var mime = GhosttyString(ptr: type.baseAddress, len: type.count)
                    return withUnsafePointer(to: &mime) { mimePointer in
                        var request = GhosttyPaste()
                        request.size = MemoryLayout<GhosttyPaste>.size
                        request.location = GHOSTTY_CLIPBOARD_LOCATION_STANDARD
                        request.source = fromClipboard ? GHOSTTY_PASTE_SOURCE_CLIPBOARD : GHOSTTY_PASTE_SOURCE_TEXT
                        request.mimes = mimePointer
                        request.mimes_len = 1
                        request.allow_unsafe = confirmed
                        request.reader = GhosttyMimeReader(
                            read: { userdata, _, writer in
                                guard let userdata, let write = writer.write else { return false }
                                let content = userdata.assumingMemoryBound(to: UnsafeBufferPointer<UInt8>.self).pointee
                                return write(writer.userdata, content.baseAddress, content.count)
                            },
                            userdata: UnsafeMutableRawPointer(mutating: contentPointer)
                        )
                        switch ghostty_terminal_paste(terminal, &request, nil) {
                        case GHOSTTY_SUCCESS: return .done
                        case GHOSTTY_REJECTED: return .needsConfirmation
                        default: return .failed
                        }
                    }
                }
            }
        }
    }

    // MARK: - Links

    /// The address a program attached to this cell (OSC 8), if any.
    func attachedLink(at cell: GridPoint) -> String? {
        guard var ref = terminal?.ref(at: cell) else { return nil }
        var count = 0
        guard ghostty_grid_ref_hyperlink_uri(&ref, nil, 0, &count) == GHOSTTY_OUT_OF_SPACE, count > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: count)
        guard ghostty_grid_ref_hyperlink_uri(&ref, &bytes, count, &count) == GHOSTTY_SUCCESS else { return nil }
        return String(decoding: bytes.prefix(count), as: UTF8.self)
    }
}

extension GhosttyVT {
    /// How far along its line the cursor is.
    var cursorColumn: Int {
        var column: UInt16 = 0
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_X, &column)
        return Int(column)
    }

    /// The end of the history and the screen as plain text, or all of it.
    func text(lastRows: Int?) -> String? {
        let total = scroll.total
        return total > 0 ? text(rows: max(0, total - (lastRows ?? total))...(total - 1)) : nil
    }

    /// These lines, counted from the top of the history.
    func text(rows: ClosedRange<Int>) -> String? {
        guard let terminal else { return nil }
        func ref(_ x: Int, _ y: Int) -> GhosttyGridRef? {
            var point = GhosttyPoint()
            point.tag = GHOSTTY_POINT_TAG_SCREEN
            point.value.coordinate = GhosttyPointCoordinate(x: UInt16(x), y: UInt32(y))
            var ref = GhosttyGridRef()
            return ghostty_terminal_grid_ref(terminal, point, &ref) == GHOSTTY_SUCCESS ? ref : nil
        }
        guard let start = ref(0, rows.lowerBound), let end = ref(cols - 1, rows.upperBound) else { return nil }
        return plainText(of: GhosttySelection(start: start, end: end, rectangle: false))
    }
}
