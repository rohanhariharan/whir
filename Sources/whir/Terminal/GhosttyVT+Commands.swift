import Foundation
import GhosttyVt

/// Where one command's output starts and ends. The places move with the text as
/// it scrolls and as the window changes size.
final class CommandMark {
    fileprivate var start: GhosttyTrackedGridRef?
    fileprivate var end: GhosttyTrackedGridRef?
    /// As it was typed, if the shell says.
    let line: String?
    fileprivate(set) var isOver = false
    fileprivate(set) var exitCode: Int32?
    /// It cleared the screen, so the line it was typed on is gone.
    fileprivate var isCleared = false
    /// To notice that: the line above the output, how far down the screen the
    /// output began, and how wide the screen was.
    fileprivate var began: (above: String, down: Int, cols: Int)?

    fileprivate init(line: String?) { self.line = line }

    deinit {
        ghostty_tracked_grid_ref_free(start)
        ghostty_tracked_grid_ref_free(end)
    }

    /// Counted from the top of the history. Nil once that line is gone.
    fileprivate static func row(_ ref: GhosttyTrackedGridRef?) -> Int? {
        var point = GhosttyPointCoordinate()
        guard let ref, ghostty_tracked_grid_ref_point(ref, GHOSTTY_POINT_TAG_SCREEN, &point) == GHOSTTY_SUCCESS else { return nil }
        return Int(point.y)
    }

    /// The line the command is on, just above what it printed.
    var row: Int? { Self.row(start).map { max(0, $0 - 1) } }

    /// The same to hand over to another terminal that shows the same text.
    struct Saved: Codable {
        var start: Int
        var end: Int?
        var exitCode: Int32?
        var line: String?
        var isCleared: Bool?
    }

    var saved: Saved? {
        Self.row(start).flatMap { start in
            let end = Self.row(end)
            return isOver && end == nil ? nil : Saved(start: start, end: end, exitCode: exitCode, line: line, isCleared: isCleared)
        }
    }
}

extension GhosttyVT {
    private static let commandsKept = 500

    private var cursorRow: Int {
        var row: UInt16 = 0
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &row)
        return Int(row)
    }

    private func track(_ tag: GhosttyPointTag, _ row: Int) -> GhosttyTrackedGridRef? {
        guard let terminal else { return nil }
        var point = GhosttyPoint()
        point.tag = tag
        point.value.coordinate = GhosttyPointCoordinate(x: 0, y: UInt32(max(0, row)))
        var ref: GhosttyTrackedGridRef?
        return ghostty_terminal_grid_ref_track(terminal, point, &ref) == GHOSTTY_SUCCESS ? ref : nil
    }

    /// Commands run one after another down the screen, so anything at or below
    /// this one was on a screen that has been cleared since.
    private func forgetCommands(from row: Int, except kept: CommandMark? = nil) {
        commands.removeAll { $0 !== kept && ($0.row.map { $0 + 1 >= row } ?? true) }
    }

    func commandStarted(_ line: String?) {
        isAtPrompt = false
        guard !isFullScreen, let start = track(GHOSTTY_POINT_TAG_ACTIVE, cursorRow) else { return }
        if let row = CommandMark.row(start) { forgetCommands(from: row) }
        let mark = CommandMark(line: line)
        mark.start = start
        if cursorRow > 0, let row = CommandMark.row(start), let above = text(rows: (row - 1)...(row - 1)) {
            mark.began = (above, cursorRow, cols)
        }
        commands.append(mark)
        if commands.count > Self.commandsKept { commands.removeFirst() }
    }

    func commandEnded(_ code: Int32?) {
        guard let mark = commands.last, !mark.isOver else { return }
        (mark.isOver, mark.exitCode) = (true, code)
        guard !isFullScreen else { return }
        mark.end = track(GHOSTTY_POINT_TAG_ACTIVE, cursorRow)
        noticeClearing(of: mark)
        // It went back up, over lines that were there before.
        if let end = CommandMark.row(mark.end), CommandMark.row(mark.start).map({ $0 > end }) ?? false {
            ghostty_tracked_grid_ref_free(mark.start)
            mark.start = track(GHOSTTY_POINT_TAG_ACTIVE, cursorRow)
        }
    }

    /// A command that clears the screen goes on from the top of it, with nothing
    /// to say so but that the line above has changed.
    private func noticeClearing(of mark: CommandMark) {
        // Another width wraps that line differently, which proves nothing.
        guard let began = mark.began, began.cols == cols, let row = CommandMark.row(mark.start) else { return }
        guard row == 0 || text(rows: (row - 1)...(row - 1)) != began.above else { return }
        let top = max(0, row - began.down)
        forgetCommands(from: top + 1, except: mark)
        ghostty_tracked_grid_ref_free(mark.start)
        mark.start = track(GHOSTTY_POINT_TAG_SCREEN, top)
        (mark.began, mark.isCleared) = (nil, true)
    }

    func restoreCommands(_ saved: [CommandMark.Saved]) {
        commands = saved.compactMap { item in
            let mark = CommandMark(line: item.line)
            mark.start = track(GHOSTTY_POINT_TAG_SCREEN, item.start)
            mark.end = item.end.flatMap { track(GHOSTTY_POINT_TAG_SCREEN, $0) }
            (mark.isOver, mark.exitCode) = (item.end != nil, item.exitCode)
            mark.isCleared = item.isCleared ?? false
            return mark.start == nil ? nil : mark
        }
    }

    /// What the last command printed, or has so far. Nil if the shell never said
    /// where one starts.
    var lastOutput: (text: String, mark: CommandMark)? {
        guard !isFullScreen, let mark = commands.last else { return nil }
        if !mark.isOver { noticeClearing(of: mark) }
        // The start may have gone off the top of a full history.
        let first = CommandMark.row(mark.start) ?? 0
        let last: Int
        if mark.isOver {
            guard let end = CommandMark.row(mark.end) else { return nil }
            last = end - 1
        } else {
            last = scroll.total - rows + cursorRow
        }
        guard last >= first else { return ("", mark) }
        var text = text(rows: first...last) ?? ""
        while text.last?.isWhitespace == true { text.removeLast() }
        return (text, mark)
    }

    /// Put the command before, or after, the top of the window at the top.
    /// False if there is none that way.
    @discardableResult
    func goToCommand(older: Bool) -> Bool {
        guard !isFullScreen else { return false }
        let scroll = scroll
        let rows = commands.compactMap(\.row)
        if older {
            guard let row = rows.last(where: { $0 < scroll.offset }) else { return false }
            self.scroll(to: row)
        } else {
            guard !scroll.isAtBottom else { return false }
            if let row = rows.first(where: { $0 > scroll.offset }) { self.scroll(to: row) } else { scrollToBottom() }
        }
        return true
    }

    func scroll(to row: Int) {
        var target = GhosttyTerminalScrollViewport()
        target.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_ROW
        target.value.row = row
        ghostty_terminal_scroll_viewport(terminal, target)
    }

    enum MarkState { case waiting, worked, failed }

    /// A mark for each command on screen, by line: finished ones by how they
    /// ended, the one running and the prompt being typed at as waiting.
    var commandsInView: [(row: Int, state: MarkState)] {
        guard !isFullScreen, !commands.isEmpty || isAtPrompt else { return [] }
        let scroll = scroll
        var found: [(row: Int, state: MarkState)] = []
        if isAtPrompt {
            let row = scroll.total - rows + cursorRow
            if row >= scroll.offset, row < scroll.offset + scroll.visible { found.append((row - scroll.offset, .waiting)) }
        }
        // From the newest, which is nearly always where you are.
        for mark in commands.reversed() {
            guard let row = mark.row, row >= scroll.offset else { break }
            guard row < scroll.offset + scroll.visible, !mark.isCleared, !found.contains(where: { $0.row == row - scroll.offset }) else { continue }
            if !mark.isOver {
                found.append((row - scroll.offset, .waiting))
            } else if let code = mark.exitCode {
                found.append((row - scroll.offset, code == 0 ? .worked : .failed))
            }
        }
        return found
    }
}
