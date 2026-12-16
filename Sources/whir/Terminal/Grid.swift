import Foundation
import simd

/// One cell, as libghostty-vt describes it: a codepoint and resolved colours.
/// `fg`/`bg` carry a zero alpha when the cell has no opinion, which lets the
/// renderer fall back to the theme.
struct GridCell {
    var codepoint: UInt32 = 32
    var fg: SIMD4<Float> = .zero
    var bg: SIMD4<Float> = .zero
    var bold = false
    var italic = false
    var underline = false
    var inverse = false
    var faint = false
    var wide = false
    var continuation = false
    var selected = false
    var match = Match.none

    enum Match {
        case none, other, current
    }
}

/// A frame of the terminal, decoupled from the renderer and from libghostty.
struct GridSnapshot {
    var cols = 0
    var rows = 0
    var cells: [GridCell] = []
    /// Cells whose text is more than one codepoint, such as a letter with a
    /// separate accent. Rare, so they live beside the grid.
    var clusters: [Int: String] = [:]
    /// Rows whose text carries on in the next one.
    var wraps: [Bool] = []
    var cursorX = 0
    var cursorY = 0
    var cursorVisible = true
    var cursorShape = CursorShape.block

    enum CursorShape {
        case block, bar, underline, hollow
    }

    mutating func reset(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
        clusters.removeAll(keepingCapacity: true)
        wraps = Array(repeating: false, count: rows)
        if cells.count != cols * rows {
            cells = Array(repeating: GridCell(), count: cols * rows)
        } else {
            for index in cells.indices { cells[index] = GridCell() }
        }
    }

    /// Almost always empty, so the common case costs one check.
    func cluster(_ x: Int, _ y: Int) -> String? { clusters.isEmpty ? nil : clusters[y * cols + x] }

    subscript(x: Int, y: Int) -> GridCell {
        get { cells[y * cols + x] }
        set { cells[y * cols + x] = newValue }
    }
}
