import AppKit
import Carbon.HIToolbox
import GhosttyVt

// Typing. Keys go through the Mac's own text input first, which is what makes
// accents, Japanese and the emoji picker work, and whatever it leaves alone is
// encoded for the terminal.
extension TerminalView: NSTextInputClient {
    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags
        if flags.contains(.command) || flags.contains(.shift), scrollKey(event) { return }
        // Shortcuts belong to the menus; an unclaimed one is not text.
        if flags.contains(.command) { return }

        if isCutOff, [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)), reconnect() { return }

        let composing = hasMarkedText()
        let meta = flags.contains(.option) && Preferences.optionIsMeta
        // Control keys are never text, unless an input method is mid-word and
        // wants them for itself.
        if composing || !(meta || flags.contains(.control)) {
            typed = []
            interpretKeyEvents([event])
            let text = (typed ?? []).joined()
            typed = nil

            if !text.isEmpty {
                // One key, one character: let the encoder see both. Anything an
                // input method put together is simply text.
                if composing || text.count > 1 { send(Array(text.utf8)) }
                else { send(encode(event, text: text)) }
                return
            }
            // The key went into the word being composed, or ended it.
            if composing || hasMarkedText() { return }
        }

        let base = meta || flags.contains(.control) ? Self.text(of: event, with: flags.intersection(.shift)) : ""
        send(encode(event, text: base))
    }

    override func keyUp(with event: NSEvent) {
        guard !event.modifierFlags.contains(.command), !hasMarkedText() else { return }
        // Nothing comes back unless the program asked to hear about releases.
        let bytes = encode(event, text: "")
        if !bytes.isEmpty { session.write(bytes) }
    }

    /// What was typed is on its way, so show where it lands.
    private func send(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        ghostty?.clearSelection()
        ghostty?.scrollToBottom()
        session.write(bytes)
        requestRender()
    }

    private func encode(_ event: NSEvent, text: String) -> [UInt8] {
        let action = event.type == .keyUp
            ? GHOSTTY_KEY_ACTION_RELEASE
            : (event.isARepeat ? GHOSTTY_KEY_ACTION_REPEAT : GHOSTTY_KEY_ACTION_PRESS)
        return ghostty?.encode(
            key: Self.keys[Int(event.keyCode)] ?? GHOSTTY_KEY_UNIDENTIFIED,
            action: action,
            mods: mods(for: event),
            text: text,
            unshifted: Self.text(of: event, with: []).unicodeScalars.first,
            optionIsMeta: Preferences.optionIsMeta
        ) ?? []
    }

    /// What a key types with only these modifiers down, or nothing for keys that
    /// don't type.
    private static func text(of event: NSEvent, with flags: NSEvent.ModifierFlags) -> String {
        printable(event.characters(byApplyingModifiers: flags) ?? "")
    }

    /// AppKit reports arrows and function keys as private characters, and Return
    /// and Escape as control codes. None of those are text.
    private static func printable(_ text: String) -> String {
        let isText = text.unicodeScalars.allSatisfy {
            $0.value >= 0x20 && $0.value != 0x7f && !(0xF700...0xF8FF).contains($0.value)
        }
        return isText ? text : ""
    }

    func mods(for event: NSEvent) -> GhosttyMods {
        var mods: GhosttyMods = 0
        let flags = event.modifierFlags
        if flags.contains(.shift) { mods |= 1 << 0 }
        if flags.contains(.control) { mods |= 1 << 1 }
        if flags.contains(.option) { mods |= 1 << 2 }
        if flags.contains(.command) { mods |= 1 << 3 }
        if flags.contains(.capsLock) { mods |= 1 << 4 }
        return mods
    }

    /// Shift with Page Up and Down moves a page, ⌘ with Home and End goes all the
    /// way. Full-screen programs have no history, so they get the keys.
    private func scrollKey(_ event: NSEvent) -> Bool {
        guard let ghostty, !ghostty.isFullScreen else { return false }
        let command = event.modifierFlags.contains(.command)
        switch Int(event.keyCode) {
        case kVK_PageUp where !command: scroll { $0.scroll(rows: 1 - max(2, $0.rows)) }
        case kVK_PageDown where !command: scroll { $0.scroll(rows: max(2, $0.rows) - 1) }
        case kVK_Home where command: scroll { $0.scrollToTop() }
        case kVK_End where command: scroll { $0.scrollToBottom() }
        default: return false
        }
        return true
    }

    // MARK: - NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        marked = ""
        let text = Self.printable(Self.plain(string))
        if typed != nil {
            if !text.isEmpty { typed?.append(text) }
        } else {
            // Not from a key: the emoji picker, dictation, a click in an input
            // method's list.
            send(Array(text.utf8))
        }
        requestRender()
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = Self.plain(string)
        requestRender()
    }

    func unmarkText() {
        marked = ""
        requestRender()
    }

    func hasMarkedText() -> Bool { !marked.isEmpty }

    func markedRange() -> NSRange {
        marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count)
    }

    func selectedRange() -> NSRange { NSRange(location: marked.utf16.count, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// Where the input method puts its list of candidates.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let cell = frameOfCell(GridPoint(x: snapshot.cursorX, y: snapshot.cursorY))
        return window?.convertToScreen(convert(cell, to: nil)) ?? .zero
    }

    /// Return, arrows and the rest arrive here as editing commands. Leaving them
    /// alone lets `keyDown` encode them, and keeps AppKit from beeping.
    override func doCommand(by selector: Selector) {}

    private static func plain(_ string: Any) -> String {
        (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    }

    /// Draw the word being composed over the grid, where it is going to land.
    func drawComposition(in snapshot: inout GridSnapshot) {
        guard !marked.isEmpty, snapshot.rows > 0, snapshot.cursorY < snapshot.rows else { return }
        let cells = marked.map { character -> (text: Character, width: Int) in
            let width = character.unicodeScalars.map { Int(ghostty_unicode_codepoint_width($0.value)) }.max() ?? 1
            return (character, max(1, width))
        }
        // Near the edge it shifts left rather than running off the screen.
        let width = cells.reduce(0) { $0 + $1.width }
        var x = max(0, min(snapshot.cursorX, snapshot.cols - width))
        let y = snapshot.cursorY

        for cell in cells {
            guard x + cell.width <= snapshot.cols, let first = cell.text.unicodeScalars.first else { break }
            var grid = GridCell()
            grid.codepoint = first.value
            grid.wide = cell.width == 2
            grid.underline = .single
            snapshot[x, y] = grid
            snapshot.clusters[y * snapshot.cols + x] = cell.text.unicodeScalars.count > 1 ? String(cell.text) : nil
            if cell.width == 2 {
                var tail = GridCell()
                tail.continuation = true
                snapshot[x + 1, y] = tail
            }
            x += cell.width
        }
        snapshot.cursorX = min(x, snapshot.cols - 1)
        snapshot.cursorShape = .bar
    }

    /// Where each key sits on the board, whatever layout it types in.
    private static let keys: [Int: GhosttyKey] = [
        kVK_ANSI_A: GHOSTTY_KEY_A, kVK_ANSI_B: GHOSTTY_KEY_B, kVK_ANSI_C: GHOSTTY_KEY_C,
        kVK_ANSI_D: GHOSTTY_KEY_D, kVK_ANSI_E: GHOSTTY_KEY_E, kVK_ANSI_F: GHOSTTY_KEY_F,
        kVK_ANSI_G: GHOSTTY_KEY_G, kVK_ANSI_H: GHOSTTY_KEY_H, kVK_ANSI_I: GHOSTTY_KEY_I,
        kVK_ANSI_J: GHOSTTY_KEY_J, kVK_ANSI_K: GHOSTTY_KEY_K, kVK_ANSI_L: GHOSTTY_KEY_L,
        kVK_ANSI_M: GHOSTTY_KEY_M, kVK_ANSI_N: GHOSTTY_KEY_N, kVK_ANSI_O: GHOSTTY_KEY_O,
        kVK_ANSI_P: GHOSTTY_KEY_P, kVK_ANSI_Q: GHOSTTY_KEY_Q, kVK_ANSI_R: GHOSTTY_KEY_R,
        kVK_ANSI_S: GHOSTTY_KEY_S, kVK_ANSI_T: GHOSTTY_KEY_T, kVK_ANSI_U: GHOSTTY_KEY_U,
        kVK_ANSI_V: GHOSTTY_KEY_V, kVK_ANSI_W: GHOSTTY_KEY_W, kVK_ANSI_X: GHOSTTY_KEY_X,
        kVK_ANSI_Y: GHOSTTY_KEY_Y, kVK_ANSI_Z: GHOSTTY_KEY_Z,
        kVK_ANSI_0: GHOSTTY_KEY_DIGIT_0, kVK_ANSI_1: GHOSTTY_KEY_DIGIT_1, kVK_ANSI_2: GHOSTTY_KEY_DIGIT_2,
        kVK_ANSI_3: GHOSTTY_KEY_DIGIT_3, kVK_ANSI_4: GHOSTTY_KEY_DIGIT_4, kVK_ANSI_5: GHOSTTY_KEY_DIGIT_5,
        kVK_ANSI_6: GHOSTTY_KEY_DIGIT_6, kVK_ANSI_7: GHOSTTY_KEY_DIGIT_7, kVK_ANSI_8: GHOSTTY_KEY_DIGIT_8,
        kVK_ANSI_9: GHOSTTY_KEY_DIGIT_9,
        kVK_ANSI_Grave: GHOSTTY_KEY_BACKQUOTE, kVK_ANSI_Backslash: GHOSTTY_KEY_BACKSLASH,
        kVK_ANSI_LeftBracket: GHOSTTY_KEY_BRACKET_LEFT, kVK_ANSI_RightBracket: GHOSTTY_KEY_BRACKET_RIGHT,
        kVK_ANSI_Comma: GHOSTTY_KEY_COMMA, kVK_ANSI_Equal: GHOSTTY_KEY_EQUAL, kVK_ANSI_Minus: GHOSTTY_KEY_MINUS,
        kVK_ANSI_Period: GHOSTTY_KEY_PERIOD, kVK_ANSI_Quote: GHOSTTY_KEY_QUOTE,
        kVK_ANSI_Semicolon: GHOSTTY_KEY_SEMICOLON, kVK_ANSI_Slash: GHOSTTY_KEY_SLASH,
        kVK_ISO_Section: GHOSTTY_KEY_INTL_BACKSLASH, kVK_JIS_Yen: GHOSTTY_KEY_INTL_YEN,
        kVK_JIS_Underscore: GHOSTTY_KEY_INTL_RO,
        kVK_Return: GHOSTTY_KEY_ENTER, kVK_Tab: GHOSTTY_KEY_TAB, kVK_Space: GHOSTTY_KEY_SPACE,
        kVK_Delete: GHOSTTY_KEY_BACKSPACE, kVK_ForwardDelete: GHOSTTY_KEY_DELETE, kVK_Escape: GHOSTTY_KEY_ESCAPE,
        kVK_Home: GHOSTTY_KEY_HOME, kVK_End: GHOSTTY_KEY_END, kVK_Help: GHOSTTY_KEY_INSERT,
        kVK_PageUp: GHOSTTY_KEY_PAGE_UP, kVK_PageDown: GHOSTTY_KEY_PAGE_DOWN,
        kVK_UpArrow: GHOSTTY_KEY_ARROW_UP, kVK_DownArrow: GHOSTTY_KEY_ARROW_DOWN,
        kVK_LeftArrow: GHOSTTY_KEY_ARROW_LEFT, kVK_RightArrow: GHOSTTY_KEY_ARROW_RIGHT,
        kVK_F1: GHOSTTY_KEY_F1, kVK_F2: GHOSTTY_KEY_F2, kVK_F3: GHOSTTY_KEY_F3, kVK_F4: GHOSTTY_KEY_F4,
        kVK_F5: GHOSTTY_KEY_F5, kVK_F6: GHOSTTY_KEY_F6, kVK_F7: GHOSTTY_KEY_F7, kVK_F8: GHOSTTY_KEY_F8,
        kVK_F9: GHOSTTY_KEY_F9, kVK_F10: GHOSTTY_KEY_F10, kVK_F11: GHOSTTY_KEY_F11, kVK_F12: GHOSTTY_KEY_F12,
        kVK_F13: GHOSTTY_KEY_F13, kVK_F14: GHOSTTY_KEY_F14, kVK_F15: GHOSTTY_KEY_F15, kVK_F16: GHOSTTY_KEY_F16,
        kVK_F17: GHOSTTY_KEY_F17, kVK_F18: GHOSTTY_KEY_F18, kVK_F19: GHOSTTY_KEY_F19, kVK_F20: GHOSTTY_KEY_F20,
        kVK_ANSI_Keypad0: GHOSTTY_KEY_NUMPAD_0, kVK_ANSI_Keypad1: GHOSTTY_KEY_NUMPAD_1,
        kVK_ANSI_Keypad2: GHOSTTY_KEY_NUMPAD_2, kVK_ANSI_Keypad3: GHOSTTY_KEY_NUMPAD_3,
        kVK_ANSI_Keypad4: GHOSTTY_KEY_NUMPAD_4, kVK_ANSI_Keypad5: GHOSTTY_KEY_NUMPAD_5,
        kVK_ANSI_Keypad6: GHOSTTY_KEY_NUMPAD_6, kVK_ANSI_Keypad7: GHOSTTY_KEY_NUMPAD_7,
        kVK_ANSI_Keypad8: GHOSTTY_KEY_NUMPAD_8, kVK_ANSI_Keypad9: GHOSTTY_KEY_NUMPAD_9,
        kVK_ANSI_KeypadPlus: GHOSTTY_KEY_NUMPAD_ADD, kVK_ANSI_KeypadMinus: GHOSTTY_KEY_NUMPAD_SUBTRACT,
        kVK_ANSI_KeypadMultiply: GHOSTTY_KEY_NUMPAD_MULTIPLY, kVK_ANSI_KeypadDivide: GHOSTTY_KEY_NUMPAD_DIVIDE,
        kVK_ANSI_KeypadDecimal: GHOSTTY_KEY_NUMPAD_DECIMAL, kVK_ANSI_KeypadEquals: GHOSTTY_KEY_NUMPAD_EQUAL,
        kVK_ANSI_KeypadEnter: GHOSTTY_KEY_NUMPAD_ENTER, kVK_ANSI_KeypadClear: GHOSTTY_KEY_NUM_LOCK,
    ]
}
