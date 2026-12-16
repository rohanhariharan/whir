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
}

/// A frame of the terminal, decoupled from the renderer and from libghostty.
struct GridSnapshot {
    var cols = 0
    var rows = 0
    var cells: [GridCell] = []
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
        if cells.count != cols * rows {
            cells = Array(repeating: GridCell(), count: cols * rows)
        } else {
            for index in cells.indices { cells[index] = GridCell() }
        }
    }

    subscript(x: Int, y: Int) -> GridCell {
        get { cells[y * cols + x] }
        set { cells[y * cols + x] = newValue }
    }
}
