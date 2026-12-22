#if canImport(AppKit)
import AppKit
#else
import Foundation
#endif
import GhosttyVt

/// libghostty-vt, wrapped. This owns the terminal: bytes go in through
/// `vt_write`, the grid comes back out of the render state, and anything the
/// terminal wants to say back to the pty (device status reports, mode queries,
/// XTVERSION) is handed to `onWritePty`.
final class GhosttyVT {
    private(set) var terminal: GhosttyTerminal?
    private(set) var pointer: PointerSelection?
    private var state: GhosttyRenderState?
    private var rowIterator: GhosttyRenderStateRowIterator?
    private var rowCells: GhosttyRenderStateRowCells?
    private var imageIterator: GhosttyRenderStateImageIterator?
    private var images: [GridImage] = []
    /// What `images` was read from.
    private var imagesGeneration: UInt64?
    private var pictures: [UInt64: Picture] = [:]
    /// Seconds from the last `fill` until an animation's next frame.
    private(set) var nextFrame: Double?
    private var keyEncoder: GhosttyKeyEncoder?
    private var keyEvent: GhosttyKeyEvent?
    private var mouseEncoder: GhosttyMouseEncoder?
    private var mouseEvent: GhosttyMouseEvent?

    /// Replies the terminal produces for the program on the other end.
    var onWritePty: ((ArraySlice<UInt8>) -> Void)?

    /// The program said what it is doing (OSC 7501). Having this set is also
    /// what makes the terminal answer when a program asks if it can.
    var onAgentReport: ((AgentReport) -> Void)?
    /// The shell is back at a prompt (OSC 133).
    var onPrompt: (() -> Void)?
    /// A program named its window.
    var onTitle: ((String) -> Void)?
    /// The shell started a command.
    var onCommandStart: (() -> Void)?
    /// Where each command is, oldest first: see GhosttyVT+Commands.
    var commands: [CommandMark] = []
    /// Jet's zsh says when it shows a prompt; true until the next command starts.
    var isAtPrompt = false

    /// The folder the shell last said it was in (OSC 7), as a path. Jet's own
    /// startup files say so at each prompt; it is how a pane on another
    /// computer knows where it is.
    var folder: String? {
        get {
            var said = GhosttyString()
            guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_PWD, &said) == GHOSTTY_SUCCESS,
                  let start = said.ptr, said.len > 0 else { return nil }
            let text = String(decoding: UnsafeBufferPointer(start: start, count: min(said.len, 4096)), as: UTF8.self)
            // file://computer/path, or a bare path.
            guard text.hasPrefix("file://") else { return text.hasPrefix("/") ? text : nil }
            let rest = text.dropFirst(7)
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            return String(rest[slash...]).removingPercentEncoding
        }
        set {
            let bytes = Array((newValue ?? "").utf8)
            bytes.withUnsafeBufferPointer { buffer in
                var string = GhosttyString(ptr: buffer.baseAddress, len: buffer.count)
                _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_PWD, &string)
            }
        }
    }
    /// The shell finished a command, and perhaps said with what exit code.
    var onCommandEnd: ((Int32?) -> Void)?

    /// The program asked for the screen to stay as it is while it draws the
    /// next one (mode 2026), or is done.
    var onHold: ((Bool) -> Void)?
    /// The program put something on the clipboard: each form of it, by its type.
    /// None at all means to clear it. False if none could be used.
    var onCopy: (([(type: String, data: Data)]) -> Bool)?
    /// The program asked what is on the clipboard (OSC 52), and waits for an
    /// answer: see `ClipboardQuestion`.
    var onClipboardQuestion: ((ClipboardQuestion) -> Void)?
    /// The text on the clipboard, for a program you have just pasted into.
    var clipboardText: (() -> String?)?
    /// The program asked for a notification (OSC 9 or 777).
    var onNotification: ((_ title: String, _ body: String) -> Void)?

    /// The program said how far along it is (OSC 9;4), or nil: it is done.
    var onProgress: ((TerminalProgress?) -> Void)?

    /// A program said how to start it again (OSC 7577). Only once asked for with
    /// `hearOwnSequences`.
    var onResumeReport: ((String) -> Void)?

    /// Listen for sequences only Jet uses: OSC 7577, and the note Jet's zsh
    /// leaves at each prompt.
    func hearOwnSequences() {
        var limit = 16 * 1024
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_UNKNOWN_MAX_BYTES, &limit)
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_UNKNOWN_SEQUENCE, unsafeBitCast(ghosttyUnknownCallback, to: UnsafeRawPointer.self))
    }

    /// Replies kept back while this is set.
    private var caught: [UInt8]?

    private(set) var cols: Int = 0
    private(set) var rows: Int = 0
    /// In pixels.
    fileprivate var cell: (width: UInt32, height: UInt32) = (0, 0)

    /// Set when the terminal title changes, so a tab can label itself.
    private(set) var title: String = ""

    /// Dev diagnostics from the last `fill`.
    private(set) var debugStats = ""

    /// With `saved`, a terminal somebody else wrote down.
    init?(cols: Int, rows: Int, saved: ArraySlice<UInt8>? = nil) {
        _ = Self.decodesPNG
        if let saved {
            terminal = Self.restore(saved)
        } else if ghostty_terminal_new(nil, &terminal, UInt16(cols), UInt16(rows)) != GHOSTTY_SUCCESS {
            terminal = nil
        }
        guard terminal != nil else { return nil }

        guard
            ghostty_render_state_new(nil, &state) == GHOSTTY_SUCCESS,
            ghostty_render_state_row_iterator_new(nil, &rowIterator) == GHOSTTY_SUCCESS,
            ghostty_render_state_row_cells_new(nil, &rowCells) == GHOSTTY_SUCCESS,
            ghostty_render_state_image_iterator_new(nil, &imageIterator) == GHOSTTY_SUCCESS,
            ghostty_key_encoder_new(nil, &keyEncoder) == GHOSTTY_SUCCESS,
            ghostty_key_event_new(nil, &keyEvent) == GHOSTTY_SUCCESS,
            ghostty_mouse_encoder_new(nil, &mouseEncoder) == GHOSTTY_SUCCESS,
            ghostty_mouse_event_new(nil, &mouseEvent) == GHOSTTY_SUCCESS
        else { return nil }

        self.cols = cols
        self.rows = rows
        if let terminal { pointer = PointerSelection(terminal: terminal) }

        // The library keeps about a page of history unless told otherwise.
        var history = 32 * 1024 * 1024
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &history)
        allowImages()

        // The pty replies are the difference between a terminal that answers
        // "where is the cursor" and one that answers nothing at all.
        ghostty_terminal_set(
            terminal, GHOSTTY_TERMINAL_OPT_USERDATA,
            UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        )
        installWritePty()
        installStatus()
    }

    deinit {
        commands = []
        pointer?.close()
        if let mouseEvent { ghostty_mouse_event_free(mouseEvent) }
        if let mouseEncoder { ghostty_mouse_encoder_free(mouseEncoder) }
        if let keyEvent { ghostty_key_event_free(keyEvent) }
        if let keyEncoder { ghostty_key_encoder_free(keyEncoder) }
        if let imageIterator { ghostty_render_state_image_iterator_free(imageIterator) }
        if let rowCells { ghostty_render_state_row_cells_free(rowCells) }
        if let rowIterator { ghostty_render_state_row_iterator_free(rowIterator) }
        if let state { ghostty_render_state_free(state) }
        if let terminal { ghostty_terminal_free(terminal) }
    }

#if canImport(AppKit)
    /// The colours a program gets when it asks for "red" or for the default, and
    /// the answer when it queries the background to pick a light or dark theme.
    func setColors(_ theme: Theme) {
        guard let terminal else { return }
        func rgb(_ v: UInt32) -> GhosttyColorRgb {
            GhosttyColorRgb(r: UInt8(v >> 16 & 0xff), g: UInt8(v >> 8 & 0xff), b: UInt8(v & 0xff))
        }
        func rgb(_ color: NSColor) -> GhosttyColorRgb {
            let c = color.simd * 255
            return GhosttyColorRgb(r: UInt8(c.x.rounded()), g: UInt8(c.y.rounded()), b: UInt8(c.z.rounded()))
        }
        var palette = Palette.ansi(named: theme.named).map { rgb($0) }
        var ink = rgb(theme.ink)
        var pane = rgb(theme.pane)
        var cursor = rgb(theme.cursor)
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, &palette)
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &ink)
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &pane)
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &cursor)
    }
#endif

    /// A colour the program set over the theme's, or nil while it is the theme's.
    private func chosen(_ now: GhosttyTerminalData, usual: GhosttyTerminalData) -> SIMD4<Float>? {
        var set = GhosttyColorRgb(r: 0, g: 0, b: 0)
        var theme = GhosttyColorRgb(r: 0, g: 0, b: 0)
        guard ghostty_terminal_get(terminal, now, &set) == GHOSTTY_SUCCESS,
              ghostty_terminal_get(terminal, usual, &theme) == GHOSTTY_SUCCESS,
              (set.r, set.g, set.b) != (theme.r, theme.g, theme.b) else { return nil }
        return SIMD4(Float(set.r) / 255, Float(set.g) / 255, Float(set.b) / 255, 1)
    }

    // MARK: - Feeding

    func write(_ bytes: ArraySlice<UInt8>) {
        guard let terminal, !bytes.isEmpty else { return }
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            ghostty_terminal_vt_write(terminal, base, buffer.count)
        }
    }

    /// Empty the screen and its history. `keepingLine` leaves the line the
    /// cursor is on, for a program that is still adding to it.
    func clear(keepingLine: Bool) {
        var isBetween = false
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_VT_GROUND, &isBetween)
        // Halfway through a sequence, this would become part of it.
        guard isBetween, !isFullScreen else { return }
        var row: UInt16 = 0
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &row)
        let above = row > 0 ? "\u{1b}[\(row)M" : ""
        let text = keepingLine ? "\u{1b}[H\(above)\u{1b}[1;\(cursorColumn + 1)H\u{1b}[3J" : "\u{1b}[H\u{1b}[2J\u{1b}[3J"
        write(ArraySlice(text.utf8))
        commands = []
    }

    func resize(cols: Int, rows: Int, cellWidth: UInt32 = 0, cellHeight: UInt32 = 0) {
        guard let terminal, cols > 0, rows > 0 else { return }
        ghostty_terminal_resize(terminal, UInt16(cols), UInt16(rows), cellWidth, cellHeight)
        self.cols = cols
        self.rows = rows
        cell = (cellWidth, cellHeight)
    }

    // MARK: - Reading the grid

    /// Pull the current terminal into `snapshot`. Everything the renderer needs
    /// comes from the render state: codepoints, resolved colours and the
    /// attribute flags.
    func fill(_ snapshot: inout GridSnapshot) {
        guard let terminal, let state, let rowIterator, let rowCells, let imageIterator else { return }
        nextFrame = advanceAnimations()
        guard ghostty_render_state_update(state, terminal) == GHOSTTY_SUCCESS else { return }

        var value: UInt16 = 0
        if ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLS, &value) == GHOSTTY_SUCCESS {
            cols = Int(value)
        }
        if ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_ROWS, &value) == GHOSTTY_SUCCESS {
            rows = Int(value)
        }

        snapshot.reset(cols: cols, rows: rows)

        var generation: UInt64 = 0
        ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_IMAGE_PLACEMENTS_GENERATION, &generation)
        if generation != imagesGeneration {
            imagesGeneration = generation
            images = images(in: state, iterator: imageIterator, known: &pictures)
        }
        snapshot.images = images

        var visible = true
        // Scrolled back far enough, the cursor is not on screen at all.
        var onScreen = true
        ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR_VIEWPORT_HAS_VALUE, &onScreen)
        if ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR_VISIBLE, &visible) == GHOSTTY_SUCCESS {
            snapshot.cursorVisible = visible && onScreen
        }
        snapshot.ink = chosen(GHOSTTY_TERMINAL_DATA_COLOR_FOREGROUND, usual: GHOSTTY_TERMINAL_DATA_COLOR_FOREGROUND_DEFAULT)
        snapshot.pane = chosen(GHOSTTY_TERMINAL_DATA_COLOR_BACKGROUND, usual: GHOSTTY_TERMINAL_DATA_COLOR_BACKGROUND_DEFAULT)
        snapshot.accent = chosen(GHOSTTY_TERMINAL_DATA_COLOR_CURSOR, usual: GHOSTTY_TERMINAL_DATA_COLOR_CURSOR_DEFAULT)
        var shape = GHOSTTY_CURSOR_STYLE_BLOCK
        if ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR_VISUAL_STYLE, &shape) == GHOSTTY_SUCCESS {
            switch shape {
            case GHOSTTY_CURSOR_STYLE_BAR: snapshot.cursorShape = .bar
            case GHOSTTY_CURSOR_STYLE_UNDERLINE: snapshot.cursorShape = .underline
            case GHOSTTY_CURSOR_STYLE_BLOCK_HOLLOW: snapshot.cursorShape = .hollow
            default: snapshot.cursorShape = .block
            }
        }
        var cursorX: UInt16 = 0
        var cursorY: UInt16 = 0
        if ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR_VIEWPORT_X, &cursorX) == GHOSTTY_SUCCESS {
            snapshot.cursorX = min(Int(cursorX), max(0, cols - 1))
        }
        if ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_CURSOR_VIEWPORT_Y, &cursorY) == GHOSTTY_SUCCESS {
            snapshot.cursorY = min(Int(cursorY), max(0, rows - 1))
        }

        // `out` is a pointer to the handle, so pass the storage itself.
        guard ghostty_render_state_get(
            state, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &self.rowIterator
        ) == GHOSTTY_SUCCESS else { return }

        var rowsSeen = 0
        var cellsSeen = 0
        var textCells = 0
        var failures = 0

        var row = 0
        while row < rows, ghostty_render_state_row_iterator_next(rowIterator) {
            rowsSeen += 1
            defer { row += 1 }
            guard ghostty_render_state_row_get(
                rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &self.rowCells
            ) == GHOSTTY_SUCCESS else { continue }

            var rawRow: GhosttyRow = 0
            if row < snapshot.rows,
               ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_RAW, &rawRow) == GHOSTTY_SUCCESS {
                ghostty_row_get(rawRow, GHOSTTY_ROW_DATA_WRAP, &snapshot.wraps[row])
            }
            var selection = GhosttyRenderStateRowSelection()
            selection.size = MemoryLayout<GhosttyRenderStateRowSelection>.size
            let selected = ghostty_render_state_row_get(
                rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_SELECTION, &selection
            ) == GHOSTTY_SUCCESS ? Int(selection.start_x)...max(Int(selection.start_x), Int(selection.end_x)) : nil

            var column = 0
            while column < cols, ghostty_render_state_row_cells_next(rowCells) {
                defer { column += 1 }
                cellsSeen += 1

                var cell = GridCell()
                cell.selected = selected?.contains(column) ?? false

                var raw: GhosttyCell = 0
                if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw)
                    == GHOSTTY_SUCCESS {
                    var codepoint: UInt32 = 32
                    if ghostty_cell_get(raw, GHOSTTY_CELL_DATA_CODEPOINT, &codepoint) == GHOSTTY_SUCCESS,
                       codepoint != 0, codepoint != Self.placeholder {
                        cell.codepoint = codepoint
                    }
                    var wide = 0
                    if ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide) == GHOSTTY_SUCCESS {
                        cell.wide = wide == 1
                        cell.continuation = wide == 2
                    }
                }

                var style = GhosttyStyle()
                if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style)
                    == GHOSTTY_SUCCESS {
                    // The C constants are function-like macros Swift can't
                    // import, so the bit positions are spelled out here. Bits
                    // 0-7 are attributes, 8-10 the underline style.
                    let flags: UInt16 = style.flags
                    cell.bold = flags & (1 << 0) != 0
                    cell.italic = flags & (1 << 1) != 0
                    cell.faint = flags & (1 << 2) != 0
                    cell.inverse = flags & (1 << 4) != 0
                    cell.underline = GridCell.Underline(rawValue: UInt8((flags >> 8) & 0x7)) ?? .single
                    if cell.underline != .none, let color = color(of: style.underline_color) { cell.underlineColor = color }
                }

                var fg = GhosttyColorRgb(r: 0, g: 0, b: 0)
                if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &fg)
                    == GHOSTTY_SUCCESS {
                    cell.fg = SIMD4<Float>(
                        Float(fg.r) / 255, Float(fg.g) / 255, Float(fg.b) / 255, 1
                    )
                }

                var bg = GhosttyColorRgb(r: 0, g: 0, b: 0)
                if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &bg)
                    == GHOSTTY_SUCCESS {
                    cell.bg = SIMD4<Float>(
                        Float(bg.r) / 255, Float(bg.g) / 255, Float(bg.b) / 255, 1
                    )
                }

                var length: UInt32 = 0
                if cell.codepoint > 32, row < snapshot.rows, column < snapshot.cols,
                   ghostty_render_state_row_cells_get(
                       rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_LEN, &length
                   ) == GHOSTTY_SUCCESS, length > 1 {
                    snapshot.clusters[row * cols + column] = cluster(length: Int(length))
                }

                if cell.codepoint > 32 { textCells += 1 }
                if row < snapshot.rows, column < snapshot.cols {
                    snapshot[column, row] = cell
                }
            }
        }
        debugStats = "rows=\(rowsSeen) cells=\(cellsSeen) text=\(textCells) failures=\(failures)"
        _ = failures
    }

    /// A colour chosen apart from the text's, or nil.
    private func color(of style: GhosttyStyleColor) -> SIMD4<Float>? {
        var rgb = style.value.rgb
        switch Int(style.tag) {
        case Int(GHOSTTY_STYLE_COLOR_RGB.rawValue): break
        case Int(GHOSTTY_STYLE_COLOR_PALETTE.rawValue):
            var palette = [GhosttyColorRgb](repeating: GhosttyColorRgb(r: 0, g: 0, b: 0), count: 256)
            guard ghostty_render_state_get(state, GHOSTTY_RENDER_STATE_DATA_COLOR_PALETTE, &palette) == GHOSTTY_SUCCESS else { return nil }
            rgb = palette[Int(style.value.palette)]
        default: return nil
        }
        return SIMD4(Float(rgb.r) / 255, Float(rgb.g) / 255, Float(rgb.b) / 255, 1)
    }

    /// The whole text of the cell being read, when it is several codepoints.
    private func cluster(length: Int) -> String {
        var codepoints = [UInt32](repeating: 0, count: length)
        codepoints.withUnsafeMutableBufferPointer { storage in
            var buffer = GhosttyCodepointBuffer(ptr: storage.baseAddress, cap: storage.count, len: 0)
            ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF, &buffer)
        }
        return String(String.UnicodeScalarView(codepoints.compactMap(Unicode.Scalar.init)))
    }

    /// The encoder converts pixel positions to cells, so it needs the surface
    /// geometry. Defaults are a 1x1 screen with 1x1 cells, which silently
    /// produces no output.
    func updateMouseSize(
        screenWidth: CGFloat,
        screenHeight: CGFloat,
        cellWidth: CGFloat,
        cellHeight: CGFloat,
        padLeft: CGFloat,
        padTop: CGFloat
    ) {
        guard let mouseEncoder else { return }
        var size = GhosttyMouseEncoderSize()
        size.size = MemoryLayout<GhosttyMouseEncoderSize>.size
        size.screen_width = UInt32(max(1, screenWidth))
        size.screen_height = UInt32(max(1, screenHeight))
        size.cell_width = UInt32(max(1, cellWidth))
        size.cell_height = UInt32(max(1, cellHeight))
        size.padding_top = UInt32(max(0, padTop))
        size.padding_left = UInt32(max(0, padLeft))
        ghostty_mouse_encoder_set(mouseEncoder, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size)
    }

    // MARK: - Input

    /// Encode a key press, repeat or release. The encoder is told the terminal's
    /// current modes first, which is how DECCKM and the kitty protocol stop
    /// being our problem.
    ///
    /// `text` is what the key typed, if anything, and `unshifted` the character
    /// it would type with nothing held down.
    func encode(
        key: GhosttyKey,
        action: GhosttyKeyAction,
        mods: GhosttyMods,
        text: String,
        unshifted: Unicode.Scalar?,
        optionIsMeta: Bool
    ) -> [UInt8] {
        guard let terminal, let keyEncoder, let keyEvent else { return [] }
        ghostty_key_encoder_set_from_terminal(keyEncoder, terminal)
        var option = optionIsMeta ? GHOSTTY_OPTION_AS_ALT_TRUE : GHOSTTY_OPTION_AS_ALT_FALSE
        ghostty_key_encoder_set(keyEncoder, GHOSTTY_KEY_ENCODER_OPT_MACOS_OPTION_AS_ALT, &option)

        ghostty_key_event_set_action(keyEvent, action)
        ghostty_key_event_set_key(keyEvent, key)
        ghostty_key_event_set_mods(keyEvent, mods)
        // Shift and Option have already had their effect on the text.
        let spent: GhosttyMods = text.isEmpty || optionIsMeta ? 0 : mods & (1 << 0 | 1 << 2)
        ghostty_key_event_set_consumed_mods(keyEvent, spent)
        ghostty_key_event_set_unshifted_codepoint(keyEvent, unshifted?.value ?? 0)

        let typed = Array(text.utf8)
        return typed.withUnsafeBufferPointer { typed in
            // The event borrows the text, so it is taken back before returning.
            ghostty_key_event_set_utf8(keyEvent, GhosttyString(ptr: typed.baseAddress, len: typed.count))
            defer { ghostty_key_event_set_utf8(keyEvent, GhosttyString(ptr: nil, len: 0)) }

            var buffer = [UInt8](repeating: 0, count: 64 + typed.count * 4)
            var written = 0
            let result = ghostty_key_encoder_encode(keyEncoder, keyEvent, &buffer, buffer.count, &written)
            guard result == GHOSTTY_SUCCESS, written > 0 else { return [] }
            return Array(buffer[0..<written])
        }
    }

    /// Encode a pointer event. Returns nothing when the program never asked
    /// for mouse reporting, which is how clicks fall through to selection.
    func encodeMouse(
        action: GhosttyMouseAction,
        button: GhosttyMouseButton?,
        x: CGFloat,
        y: CGFloat,
        mods: GhosttyMods
    ) -> [UInt8] {
        guard let terminal, let mouseEncoder, let mouseEvent else { return [] }
        ghostty_mouse_encoder_set_from_terminal(mouseEncoder, terminal)

        ghostty_mouse_event_set_action(mouseEvent, action)
        if let button {
            ghostty_mouse_event_set_button(mouseEvent, button)
        } else {
            ghostty_mouse_event_clear_button(mouseEvent)
        }
        // Some programs only want movement while a button is down.
        var held = button != nil && action != GHOSTTY_MOUSE_ACTION_RELEASE
        ghostty_mouse_encoder_set(mouseEncoder, GHOSTTY_MOUSE_ENCODER_OPT_ANY_BUTTON_PRESSED, &held)
        ghostty_mouse_event_set_mods(mouseEvent, mods)
        ghostty_mouse_event_set_position(
            mouseEvent,
            GhosttyMousePosition(x: Float(x), y: Float(y))
        )

        var buffer = [UInt8](repeating: 0, count: 64)
        var written = 0
        let result = buffer.withUnsafeMutableBufferPointer { pointer in
            ghostty_mouse_encoder_encode(
                mouseEncoder, mouseEvent, pointer.baseAddress, pointer.count, &written
            )
        }
        guard result == GHOSTTY_SUCCESS, written > 0 else { return [] }
        return Array(buffer[0..<written])
    }

    // MARK: - Effects

    private func installWritePty() {
        ghostty_terminal_set(
            terminal,
            GHOSTTY_TERMINAL_OPT_WRITE_PTY,
            unsafeBitCast(ghosttyWritePtyCallback, to: UnsafeRawPointer.self)
        )
    }

    private func installStatus() {
        ghostty_terminal_set(
            terminal,
            GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS,
            unsafeBitCast(ghosttyStatusCallback, to: UnsafeRawPointer.self)
        )
        ghostty_terminal_set(
            terminal,
            GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT,
            unsafeBitCast(ghosttyPromptCallback, to: UnsafeRawPointer.self)
        )
        ghostty_terminal_set(
            terminal,
            GHOSTTY_TERMINAL_OPT_TITLE_CHANGED,
            unsafeBitCast(ghosttyTitleCallback, to: UnsafeRawPointer.self)
        )
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SIZE, unsafeBitCast(ghosttySizeCallback, to: UnsafeRawPointer.self))
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_RENDER_HOLD, unsafeBitCast(ghosttyHoldCallback, to: UnsafeRawPointer.self))
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CLIPBOARD_WRITE, unsafeBitCast(ghosttyCopyCallback, to: UnsafeRawPointer.self))
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CLIPBOARD_READ, unsafeBitCast(ghosttyClipboardCallback, to: UnsafeRawPointer.self))
        ghostty_terminal_set(
            terminal, GHOSTTY_TERMINAL_OPT_DESKTOP_NOTIFICATION, unsafeBitCast(ghosttyNotificationCallback, to: UnsafeRawPointer.self)
        )
        ghostty_terminal_set(
            terminal, GHOSTTY_TERMINAL_OPT_PROGRESS_REPORT, unsafeBitCast(ghosttyProgressCallback, to: UnsafeRawPointer.self)
        )
    }

    fileprivate func reply(_ bytes: ArraySlice<UInt8>) {
        if caught == nil { onWritePty?(bytes) } else { caught?.append(contentsOf: bytes) }
    }

    /// The library wants its answer before it reads another byte, and a person
    /// takes longer than that. So it is told no, what it would have said to the
    /// program is kept back, and the program hears once you have decided.
    fileprivate func asked(_ read: UnsafePointer<GhosttyClipboardRead>) {
        let request = read.pointee
        func answer(_ result: GhosttyClipboardReadResult, _ text: String? = nil) {
            let type = Array("text/plain".utf8), bytes = Array((text ?? "").utf8)
            type.withUnsafeBufferPointer { type in
                bytes.withUnsafeBufferPointer { bytes in
                    var mime = GhosttyString(ptr: type.baseAddress, len: type.count)
                    var content = GhosttyClipboardContent(mime: mime, data: GhosttyString(ptr: bytes.baseAddress, len: bytes.count))
                    withUnsafePointer(to: &mime) { mime in
                        withUnsafePointer(to: &content) { content in
                            var reply = GhosttyClipboardReadReply()
                            reply.size = MemoryLayout<GhosttyClipboardReadReply>.size
                            reply.result = result
                            if text != nil { (reply.contents, reply.contents_len, reply.available, reply.available_len) = (content, 1, mime, 1) }
                            request.reply(read, &reply)
                        }
                    }
                }
            }
        }
        // You have just pasted, or it only asks what kinds of thing are there.
        if request.granted || (request.list && request.mimes_len == 0) { return answer(GHOSTTY_CLIPBOARD_READ_RESULT_SUCCESS, clipboardText?()) }

        caught = []
        answer(GHOSTTY_CLIPBOARD_READ_RESULT_DENIED)
        let refusal = caught ?? []
        caught = nil
        if let question = ClipboardQuestion(refusal: refusal), let onClipboardQuestion { onClipboardQuestion(question) }
        else if !refusal.isEmpty { onWritePty?(refusal[...]) }
    }
}

/// A program waiting to hear what is on the clipboard.
struct ClipboardQuestion {
    /// What it hears if the answer is no: an empty clipboard.
    let refusal: [UInt8]
    private let end: Int

    /// Nil for any other protocol, where a no is all there is to say.
    init?(refusal: [UInt8]) {
        guard refusal.starts(with: Array("\u{1b}]52;".utf8)), let end = refusal.dropFirst().firstIndex(where: { $0 == 0x07 || $0 == 0x1b }) else { return nil }
        self.refusal = refusal
        self.end = end
    }

    func answer(_ text: String) -> [UInt8] {
        Array(refusal[..<end]) + Array(Data(text.utf8).base64EncodedString().utf8) + Array(refusal[end...])
    }
}

/// Trampoline: libghostty hands the reply bytes back to whichever terminal
/// produced them.
private let ghosttyWritePtyCallback: @convention(c) (
    GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafePointer<UInt8>?, Int
) -> Void = { _, userdata, data, length in
    guard let userdata, let data, length > 0 else { return }
    let object = Unmanaged<GhosttyVT>.fromOpaque(userdata).takeUnretainedValue()
    object.reply(ArraySlice(UnsafeBufferPointer(start: data, count: length)))
}

private func bytes(of string: GhosttyString) -> Data {
    guard let start = string.ptr, string.len > 0 else { return Data() }
    return Data(bytes: start, count: string.len)
}

/// A program asked how big the terminal or one of its cells is, in pixels.
private let ghosttySizeCallback: @convention(c) (
    GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafeMutablePointer<GhosttySizeReportSize>?
) -> Bool = { _, userdata, size in
    guard let userdata, let size else { return false }
    let object = Unmanaged<GhosttyVT>.fromOpaque(userdata).takeUnretainedValue()
    guard object.cell.width > 0, object.cell.height > 0 else { return false }
    size.pointee = GhosttySizeReportSize(
        rows: UInt16(clamping: object.rows), columns: UInt16(clamping: object.cols),
        cell_width: object.cell.width, cell_height: object.cell.height
    )
    return true
}

private let ghosttyHoldCallback: @convention(c) (GhosttyTerminal?, UnsafeMutableRawPointer?, Bool) -> Void = { _, userdata, held in
    guard let userdata else { return }
    Unmanaged<GhosttyVT>.fromOpaque(userdata).takeUnretainedValue().onHold?(held)
}

private let ghosttyCopyCallback: @convention(c) (
    GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafePointer<GhosttyClipboardWrite>?
) -> Void = { _, userdata, write in
    guard let userdata, let write else { return }
    let object = Unmanaged<GhosttyVT>.fromOpaque(userdata).takeUnretainedValue()
    let contents = UnsafeBufferPointer(start: write.pointee.contents, count: write.pointee.contents_len)
        .map { (type: String(decoding: bytes(of: $0.mime), as: UTF8.self), data: bytes(of: $0.data)) }
    var reply = GhosttyClipboardWriteReply()
    reply.size = MemoryLayout<GhosttyClipboardWriteReply>.size
    reply.result = object.onCopy?(contents) == true ? GHOSTTY_CLIPBOARD_WRITE_RESULT_SUCCESS : GHOSTTY_CLIPBOARD_WRITE_RESULT_UNSUPPORTED
    write.pointee.reply(write, &reply)
}

private let ghosttyClipboardCallback: @convention(c) (
    GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafePointer<GhosttyClipboardRead>?
) -> Void = { _, userdata, read in
    guard let userdata, let read else { return }
    Unmanaged<GhosttyVT>.fromOpaque(userdata).takeUnretainedValue().asked(read)
}

private let ghosttyNotificationCallback: @convention(c) (
    GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafePointer<GhosttyTerminalDesktopNotification>?
) -> Void = { _, userdata, note in
    guard let userdata, let note = note?.pointee else { return }
    Unmanaged<GhosttyVT>.fromOpaque(userdata).takeUnretainedValue()
        .onNotification?(String(decoding: bytes(of: note.title), as: UTF8.self), String(decoding: bytes(of: note.body), as: UTF8.self))
}

private let ghosttyProgressCallback: @convention(c) (
    GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafePointer<GhosttyTerminalProgressReport>?
) -> Void = { _, userdata, report in
    guard let userdata, let report = report?.pointee else { return }
    let fraction = report.progress < 0 ? nil : Double(report.progress) / 100
    let progress: TerminalProgress? = switch report.state {
    case GHOSTTY_TERMINAL_PROGRESS_STATE_SET: TerminalProgress(kind: .running, fraction: fraction ?? 0)
    case GHOSTTY_TERMINAL_PROGRESS_STATE_ERROR: TerminalProgress(kind: .failed, fraction: fraction)
    case GHOSTTY_TERMINAL_PROGRESS_STATE_PAUSE: TerminalProgress(kind: .paused, fraction: fraction)
    case GHOSTTY_TERMINAL_PROGRESS_STATE_INDETERMINATE: TerminalProgress(kind: .running, fraction: nil)
    default: nil
    }
    Unmanaged<GhosttyVT>.fromOpaque(userdata).takeUnretainedValue().onProgress?(progress)
}

private let ghosttyStatusCallback: @convention(c) (
    GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafePointer<GhosttyTerminalProgramStatus>?
) -> Void = { _, userdata, report in
    guard let userdata, let report = report?.pointee else { return }
    let object = Unmanaged<GhosttyVT>.fromOpaque(userdata).takeUnretainedValue()

    // The strings die with this call, so they are copied here.
    func copy(_ string: GhosttyString) -> String {
        guard let bytes = string.ptr, string.len > 0 else { return "" }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: string.len), as: UTF8.self)
    }
    let state: AgentState?
    switch report.state {
    case GHOSTTY_PROGRAM_STATUS_STATE_IDLE: state = .idle
    case GHOSTTY_PROGRAM_STATUS_STATE_WORKING: state = .working
    case GHOSTTY_PROGRAM_STATUS_STATE_DONE: state = .done
    case GHOSTTY_PROGRAM_STATUS_STATE_BLOCKED: state = .blocked
    case GHOSTTY_PROGRAM_STATUS_STATE_ERROR: state = .error
    case GHOSTTY_PROGRAM_STATUS_STATE_CLEAR: state = nil
    default: return
    }
    object.onAgentReport?(AgentReport(
        id: copy(report.id), state: state, message: copy(report.message), title: copy(report.title)
    ))
}

private let ghosttyTitleCallback: @convention(c) (GhosttyTerminal?, UnsafeMutableRawPointer?) -> Void = { terminal, userdata in
    guard let terminal, let userdata else { return }
    var title = GhosttyString()
    guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_TITLE, &title) == GHOSTTY_SUCCESS else { return }
    // Borrowed until the next title. One line, and no longer than could show.
    let text = title.ptr.map { String(decoding: UnsafeBufferPointer(start: $0, count: min(title.len, 1000)), as: UTF8.self) } ?? ""
    let clean = String(text.unicodeScalars.filter { $0.properties.generalCategory != .control && $0.properties.generalCategory != .format })
    Unmanaged<GhosttyVT>.fromOpaque(userdata).takeUnretainedValue().onTitle?(clean.trimmingCharacters(in: .whitespaces))
}

private let ghosttyUnknownCallback: @convention(c) (
    GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafePointer<GhosttyTerminalUnknownSequence>?
) -> Void = { _, userdata, sequence in
    guard let userdata, let sequence = sequence?.pointee, sequence.tag == GHOSTTY_TERMINAL_UNKNOWN_SEQUENCE_OSC,
          !sequence.value.osc.truncated else { return }
    let text = String(decoding: bytes(of: sequence.value.osc.content), as: UTF8.self)
    let object = Unmanaged<GhosttyVT>.fromOpaque(userdata).takeUnretainedValue()
    if text == "7777;whir-prompt" { object.isAtPrompt = true; return }
    guard text.hasPrefix("7577;") else { return }
    object.onResumeReport?(String(text.dropFirst(5)))
}

private let ghosttyPromptCallback: @convention(c) (
    GhosttyTerminal?, UnsafeMutableRawPointer?, UnsafePointer<GhosttyTerminalSemanticPrompt>?
) -> Void = { _, userdata, event in
    guard let userdata, let event = event?.pointee else { return }
    let object = Unmanaged<GhosttyVT>.fromOpaque(userdata).takeUnretainedValue()
    switch event.kind {
    case GHOSTTY_SEMANTIC_PROMPT_PROMPT_START:
        // Shells that mark prompts themselves, like fish 4, need no note from Jet.
        object.isAtPrompt = true
        object.onPrompt?()
    case GHOSTTY_SEMANTIC_PROMPT_OUTPUT_START:
        let line = event.command.len == 0 ? nil : String(decoding: bytes(of: event.command), as: UTF8.self)
        object.commandStarted(line)
        object.onCommandStart?()
    case GHOSTTY_SEMANTIC_PROMPT_COMMAND_END:
        let code = event.has_exit_code ? event.exit_code : nil
        object.commandEnded(code)
        object.onCommandEnd?(code)
    default: break
    }
}
