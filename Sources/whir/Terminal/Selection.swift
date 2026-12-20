import AppKit
import GhosttyVt

/// A cell on screen, counted from the top-left of what is visible.
struct GridPoint: Equatable {
    var x: Int
    var y: Int
}

/// Turns pointer events into a text selection. libghostty decides what a click,
/// double click, triple click or drag means; this only feeds it events.
final class PointerSelection {
    struct Geometry {
        var cols: Int
        var cellWidth: CGFloat
        var padLeft: CGFloat
        var height: CGFloat
    }

    private let terminal: GhosttyTerminal
    private var gesture: GhosttySelectionGesture?
    private var pressEvent: GhosttySelectionGestureEvent?
    private var dragEvent: GhosttySelectionGestureEvent?
    private var tickEvent: GhosttySelectionGestureEvent?
    private var releaseEvent: GhosttySelectionGestureEvent?

    init(terminal: GhosttyTerminal) {
        self.terminal = terminal
        ghostty_selection_gesture_new(nil, &gesture)
        ghostty_selection_gesture_event_new(nil, &pressEvent, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_PRESS)
        ghostty_selection_gesture_event_new(nil, &dragEvent, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_DRAG)
        ghostty_selection_gesture_event_new(nil, &tickEvent, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_AUTOSCROLL_TICK)
        ghostty_selection_gesture_event_new(nil, &releaseEvent, GHOSTTY_SELECTION_GESTURE_EVENT_TYPE_RELEASE)
    }

    /// Must run while the terminal is still alive.
    func close() {
        for event in [pressEvent, dragEvent, tickEvent, releaseEvent] { ghostty_selection_gesture_event_free(event) }
        ghostty_selection_gesture_free(gesture, terminal)
        gesture = nil
    }

    func press(at cell: GridPoint, position: CGPoint, time: TimeInterval, cellWidth: CGFloat) {
        guard let pressEvent, var ref = terminal.ref(at: cell) else { return }
        var position = GhosttySurfacePosition(x: position.x, y: position.y)
        var distance = Double(cellWidth)
        var time = UInt64(time * 1_000_000_000)
        var interval = UInt64(NSEvent.doubleClickInterval * 1_000_000_000)
        ghostty_selection_gesture_event_set(pressEvent, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &ref)
        ghostty_selection_gesture_event_set(pressEvent, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, &position)
        ghostty_selection_gesture_event_set(pressEvent, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REPEAT_DISTANCE, &distance)
        ghostty_selection_gesture_event_set(pressEvent, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_TIME_NS, &time)
        ghostty_selection_gesture_event_set(pressEvent, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REPEAT_INTERVAL_NS, &interval)
        // A plain click selects nothing, which is how it clears a selection.
        terminal.select(apply(pressEvent))
    }

    func drag(to cell: GridPoint, position: CGPoint, rectangle: Bool, geometry: Geometry) {
        guard let dragEvent, var ref = terminal.ref(at: cell) else { return }
        ghostty_selection_gesture_event_set(dragEvent, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &ref)
        configure(dragEvent, position: position, rectangle: rectangle, geometry: geometry)
        terminal.select(apply(dragEvent))
    }

    /// The pointer is being held past the top or bottom edge, so the text should
    /// keep scrolling underneath it.
    var wantsAutoscroll: Bool {
        var direction = GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE
        ghostty_selection_gesture_get(gesture, terminal, GHOSTTY_SELECTION_GESTURE_DATA_AUTOSCROLL, &direction)
        return direction != GHOSTTY_SELECTION_GESTURE_AUTOSCROLL_NONE
    }

    func autoscroll(at cell: GridPoint, position: CGPoint, rectangle: Bool, geometry: Geometry) {
        guard let tickEvent else { return }
        var viewport = GhosttyPointCoordinate(x: UInt16(cell.x), y: UInt32(cell.y))
        ghostty_selection_gesture_event_set(tickEvent, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_VIEWPORT, &viewport)
        configure(tickEvent, position: position, rectangle: rectangle, geometry: geometry)
        if let selection = apply(tickEvent) { terminal.select(selection) }
    }

    func release(at cell: GridPoint) {
        guard let releaseEvent else { return }
        if var ref = terminal.ref(at: cell) {
            ghostty_selection_gesture_event_set(releaseEvent, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, &ref)
        } else {
            ghostty_selection_gesture_event_set(releaseEvent, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_REF, nil)
        }
        _ = apply(releaseEvent)
    }

    private func configure(
        _ event: GhosttySelectionGestureEvent, position: CGPoint, rectangle: Bool, geometry: Geometry
    ) {
        var position = GhosttySurfacePosition(x: position.x, y: position.y)
        var rectangle = rectangle
        var shape = GhosttySelectionGestureGeometry(
            columns: UInt32(max(1, geometry.cols)),
            cell_width: UInt32(max(1, geometry.cellWidth)),
            padding_left: UInt32(max(0, geometry.padLeft)),
            screen_height: UInt32(max(1, geometry.height))
        )
        ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_POSITION, &position)
        ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_RECTANGLE, &rectangle)
        ghostty_selection_gesture_event_set(event, GHOSTTY_SELECTION_GESTURE_EVENT_OPT_GEOMETRY, &shape)
    }

    private func apply(_ event: GhosttySelectionGestureEvent) -> GhosttySelection? {
        var selection = GhosttySelection()
        let result = ghostty_selection_gesture_event(gesture, terminal, event, &selection)
        return result == GHOSTTY_SUCCESS ? selection : nil
    }
}

extension GhosttyTerminal {
    func ref(at cell: GridPoint) -> GhosttyGridRef? {
        var point = GhosttyPoint()
        point.tag = GHOSTTY_POINT_TAG_VIEWPORT
        point.value.coordinate = GhosttyPointCoordinate(x: UInt16(max(0, cell.x)), y: UInt32(max(0, cell.y)))
        var ref = GhosttyGridRef()
        return ghostty_terminal_grid_ref(self, point, &ref) == GHOSTTY_SUCCESS ? ref : nil
    }

    func select(_ selection: GhosttySelection?) {
        if var selection {
            ghostty_terminal_set(self, GHOSTTY_TERMINAL_OPT_SELECTION, &selection)
        } else {
            ghostty_terminal_set(self, GHOSTTY_TERMINAL_OPT_SELECTION, nil)
        }
    }

    /// Where a cell is on screen, or nil when it is scrolled out of view.
    func viewportPoint(of ref: GhosttyGridRef) -> GridPoint? {
        var ref = ref
        var point = GhosttyPointCoordinate()
        guard ghostty_terminal_point_from_grid_ref(self, &ref, GHOSTTY_POINT_TAG_VIEWPORT, &point) == GHOSTTY_SUCCESS
        else { return nil }
        return GridPoint(x: Int(point.x), y: Int(point.y))
    }
}

/// A search over the screen and everything scrolled off it.
final class TerminalSearch {
    private let terminal: GhosttyTerminal
    private var search: GhosttySearch?
    /// Jump to the newest match once the first results of a new search arrive.
    private var wantsFirstMatch = false
    /// How many newer ones to pass on the way to it.
    private var newer = 0

    init?(terminal: GhosttyTerminal) {
        self.terminal = terminal
        guard ghostty_search_new(nil, &search, terminal) == GHOSTTY_SUCCESS else { return nil }
    }

    deinit { ghostty_search_free(search) }

    func look(for text: String, newer: Int = 0) {
        self.newer = newer
        var bytes = Array(text.utf8)
        bytes.withUnsafeMutableBufferPointer { buffer in
            var needle = GhosttyString(ptr: UnsafePointer(buffer.baseAddress), len: buffer.count)
            ghostty_search_set(search, GHOSTTY_SEARCH_OPT_NEEDLE, &needle)
        }
        wantsFirstMatch = !text.isEmpty
    }

    /// Do a few milliseconds of work. Returns true while there is more to do,
    /// so a long history never holds up a frame.
    func advance() -> Bool {
        let deadline = CACurrentMediaTime() + 0.004
        var status = GHOSTTY_SEARCH_STATUS_FEED_REQUIRED
        repeat {
            guard ghostty_search_feed(search) == GHOSTTY_SUCCESS else { return false }
            repeat {
                guard ghostty_search_tick(search, &status) == GHOSTTY_SUCCESS else { return false }
            } while status == GHOSTTY_SEARCH_STATUS_RUNNING && CACurrentMediaTime() < deadline
        } while status != GHOSTTY_SEARCH_STATUS_COMPLETE && CACurrentMediaTime() < deadline

        let isDone = status == GHOSTTY_SEARCH_STATUS_COMPLETE
        if wantsFirstMatch, total > newer || isDone && total > 0 {
            wantsFirstMatch = false
            for _ in 0...min(newer, total - 1) { selectOlder() }
        }
        return status != GHOSTTY_SEARCH_STATUS_COMPLETE
    }

    func selectOlder() { ghostty_search_select_next(search) }
    func selectNewer() { ghostty_search_select_prev(search) }

    var total: Int {
        var count = 0
        ghostty_search_get(search, GHOSTTY_SEARCH_DATA_TOTAL_MATCHES, &count)
        return count
    }

    /// Counted from the newest match, starting at 0.
    var current: Int? {
        var index = 0
        return ghostty_search_get(search, GHOSTTY_SEARCH_DATA_SELECTED_INDEX, &index) == GHOSTTY_SUCCESS ? index : nil
    }

    /// Mark the matches that are on screen.
    func highlight(in snapshot: inout GridSnapshot) {
        var buffer = GhosttySelectionBuffer(ptr: nil, cap: 0, len: 0)
        ghostty_search_get(search, GHOSTTY_SEARCH_DATA_VIEWPORT_MATCHES, &buffer)
        if buffer.len > 0 {
            var matches = [GhosttySelection](repeating: GhosttySelection(), count: buffer.len)
            let found = matches.withUnsafeMutableBufferPointer { storage -> Int in
                buffer = GhosttySelectionBuffer(ptr: storage.baseAddress, cap: storage.count, len: 0)
                let result = ghostty_search_get(search, GHOSTTY_SEARCH_DATA_VIEWPORT_MATCHES, &buffer)
                return result == GHOSTTY_SUCCESS ? buffer.len : 0
            }
            for match in matches.prefix(found) { mark(match, as: .other, in: &snapshot) }
        }
        var selected = GhosttySelection()
        if ghostty_search_get(search, GHOSTTY_SEARCH_DATA_SELECTED_MATCH, &selected) == GHOSTTY_SUCCESS {
            mark(selected, as: .current, in: &snapshot)
        }
    }

    private func mark(_ match: GhosttySelection, as kind: GridCell.Match, in snapshot: inout GridSnapshot) {
        guard let start = terminal.viewportPoint(of: match.start),
              let end = terminal.viewportPoint(of: match.end),
              start.y < snapshot.rows, end.y >= start.y else { return }
        for y in start.y...min(end.y, snapshot.rows - 1) {
            let first = y == start.y ? start.x : 0
            let last = min(y == end.y ? end.x : snapshot.cols - 1, snapshot.cols - 1)
            guard first <= last else { continue }
            for x in first...last { snapshot[x, y].match = kind }
        }
    }
}
