import GhosttyVt

/// A cell on screen, counted from the top-left of what is visible.
struct GridPoint: Equatable {
    var x: Int
    var y: Int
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
