import AppKit
import GhosttyVt

// Being driven by commands rather than by hand.
extension TerminalView {
    /// What a program in here needs to find its way back to us.
    var controlVariables: [String: String] {
        var variables = [Control.socketVariable: Control.serverPath, "PATH": CommandLink.directory.path]
        variables[Control.paneVariable] = paneID
        for name in [Control.socketVariable, Control.paneVariable] { variables[Control.legacy(name)] = variables[name] }
        return variables
    }

    /// Text sent while a shell is still starting is shown twice and can be
    /// thrown away by its setup. So input waits until the first output has been
    /// followed by a moment of quiet, which is a prompt.
    func waitForPrompt() {
        let started = Date()
        var connected = started, isIn = host == nil
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            guard let self, !self.isCutOff else { return timer.invalidate() }
            // Until you are signed in, it would be typed as your password.
            if !isIn {
                guard self.session.isConnected, !self.usesTmux || self.session.place != .nowhere else { return }
                isIn = true
                // However long signing in took.
                connected = Date()
            }
            let spoke = self.lastOutput > started
            let quiet = Date().timeIntervalSince(self.lastOutput) > 0.25
            guard (spoke && quiet) || Date().timeIntervalSince(connected) > 5 else { return }
            timer.invalidate()
            self.isReady = true
            let waiting = self.pending
            self.pending = []
            waiting.forEach { $0() }
        }
    }

    func whenReady(_ action: @escaping () -> Void) {
        if isReady { action() } else { pending.append(action) }
    }

    /// Type a command and run it.
    func run(_ command: String) {
        whenReady { [weak self] in
            self?.send(text: command)
            self?.press(.enter)
        }
    }

    /// Handed over as a paste, so a program that can tell the difference takes
    /// several lines as one piece of text instead of several commands.
    func send(text: String) {
        guard !text.isEmpty else { return }
        _ = ghostty?.paste(text, fromClipboard: false, confirmed: true)
    }

    /// A program that has the whole screen looks after it itself.
    var canClear: Bool { isReady && ghostty?.isFullScreen == false }

    func clear() {
        guard canClear else { return }
        let isAtPrompt = session.foregroundProgram() == nil
        ghostty?.clear(keepingLine: !isAtPrompt)
        session.clear(keepingLine: !isAtPrompt)
        // ⌃L, for the shell to draw its prompt again with what you had typed.
        if isAtPrompt { session.write([12]) }
        requestRender()
    }

    /// The command line in front, as it was typed if the shell says. Nil at a
    /// prompt.
    var runningCommand: String? {
        guard host == nil, let program = session.foregroundProgram() else { return nil }
        if let mark = ghostty?.commands.last, !mark.isOver, let line = mark.line { return line.trimmingCharacters(in: .whitespacesAndNewlines) }
        return program
    }

    var hasCommands: Bool { ghostty.map { !$0.commands.isEmpty && !$0.isFullScreen } ?? false }

    func goToCommand(older: Bool) {
        guard ghostty?.goToCommand(older: older) == true else { return }
        showScrollThumb()
        requestRender()
    }

    /// False if it printed nothing.
    func copyLastOutput() -> Bool {
        guard let text = ghostty?.lastOutput?.text, !text.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string)
    }

    func press(_ key: KeyName) {
        if key.key == GHOSTTY_KEY_ENTER, reconnect() { return }
        exitCode = nil
        let bytes = ghostty?.encode(
            key: key.key, action: GHOSTTY_KEY_ACTION_PRESS, mods: key.mods,
            text: key.text, unshifted: key.unshifted, optionIsMeta: true
        ) ?? []
        session.write(bytes)
    }

    /// Nobody is busy in here: the agent isn't working, or the shell has its
    /// terminal back. Nil when a program is running that doesn't say.
    var isSettled: Bool? {
        if !pending.isEmpty || !isReady { return false }
        if session.foregroundProgram() == nil { return true }
        return isReporting ? activity?.state != .working : nil
    }

    /// The last `lines` lines, or everything. Lines the terminal wrapped are
    /// joined back together.
    func text(lines: Int?) -> String { ghostty?.text(lastRows: lines) ?? "" }
}

/// A key as commands spell it: `enter`, `ctrl-c`, `shift-tab`, `alt-b`.
struct KeyName {
    var key: GhosttyKey
    var mods: GhosttyMods = 0
    var text = ""
    var unshifted: Unicode.Scalar?

    static let enter = KeyName(key: GHOSTTY_KEY_ENTER)

    static let names: [String: GhosttyKey] = [
        "enter": GHOSTTY_KEY_ENTER, "return": GHOSTTY_KEY_ENTER, "tab": GHOSTTY_KEY_TAB,
        "escape": GHOSTTY_KEY_ESCAPE, "esc": GHOSTTY_KEY_ESCAPE, "backspace": GHOSTTY_KEY_BACKSPACE,
        "delete": GHOSTTY_KEY_DELETE, "up": GHOSTTY_KEY_ARROW_UP, "down": GHOSTTY_KEY_ARROW_DOWN,
        "left": GHOSTTY_KEY_ARROW_LEFT, "right": GHOSTTY_KEY_ARROW_RIGHT, "home": GHOSTTY_KEY_HOME,
        "end": GHOSTTY_KEY_END, "pageup": GHOSTTY_KEY_PAGE_UP, "pagedown": GHOSTTY_KEY_PAGE_DOWN,
        "f1": GHOSTTY_KEY_F1, "f2": GHOSTTY_KEY_F2, "f3": GHOSTTY_KEY_F3, "f4": GHOSTTY_KEY_F4,
        "f5": GHOSTTY_KEY_F5, "f6": GHOSTTY_KEY_F6, "f7": GHOSTTY_KEY_F7, "f8": GHOSTTY_KEY_F8,
        "f9": GHOSTTY_KEY_F9, "f10": GHOSTTY_KEY_F10, "f11": GHOSTTY_KEY_F11, "f12": GHOSTTY_KEY_F12,
    ]

    init(key: GhosttyKey) { self.key = key }

    init?(_ name: String) {
        let (parts, last) = splitKeyName(name)
        for part in parts {
            switch part.lowercased() {
            case "shift": mods |= 1 << 0
            case "ctrl", "control": mods |= 1 << 1
            case "alt", "option", "meta": mods |= 1 << 2
            default: return nil
            }
        }
        if last.lowercased() == "space" {
            key = GHOSTTY_KEY_SPACE
            text = " "
            unshifted = " "
        } else if let named = Self.names[last.lowercased()] {
            key = named
        } else if last.unicodeScalars.count == 1, let scalar = last.unicodeScalars.first, scalar.value > 32 {
            let lower = last.lowercased().unicodeScalars.first!
            key = GHOSTTY_KEY_UNIDENTIFIED
            if ("a"..."z").contains(lower) {
                key = GhosttyKey(GHOSTTY_KEY_A.rawValue + GhosttyKey.RawValue(lower.value - 97))
            } else if ("0"..."9").contains(lower) {
                key = GhosttyKey(GHOSTTY_KEY_DIGIT_0.rawValue + GhosttyKey.RawValue(lower.value - 48))
            }
            text = mods & 1 != 0 ? last.uppercased() : last
            unshifted = lower
        } else {
            return nil
        }
    }
}

/// `ctrl-shift-a` is a, held with two others. `alt--` is a dash held with one.
func splitKeyName(_ name: String) -> (modifiers: [String], key: String) {
    let isDash = name == "-" || name.hasSuffix("--")
    var parts = (isDash ? String(name.dropLast()) : name)
        .split(separator: "-", omittingEmptySubsequences: isDash).map(String.init)
    let key = isDash ? "-" : parts.popLast() ?? ""
    return (parts, key)
}
