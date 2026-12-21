import Foundation

/// A shell on another computer lives in tmux there, if it has it, so that it
/// outlasts the connection. tmux is spoken to in its control mode, which passes
/// on what programs print just as they printed it: Whir draws, scrolls and
/// searches it like any other shell, and tmux is never seen.
///
/// This sits in the keeper, between ssh and everything else.
final class TmuxLink {
    enum Place: Int, Codable {
        /// Signing in, or not there yet.
        case nowhere
        /// A plain shell: there is no tmux over there, or it is too old.
        case shell
        case tmux
    }

    private enum Stage { case before, shell, attaching, attached, over }
    private var stage = Stage.before
    var place: Place {
        switch stage {
        case .before, .attaching: return .nowhere
        case .shell: return .shell
        case .attached, .over: return .tmux
        }
    }

    /// What programs print, as they printed it.
    private let print: ([UInt8]) -> Void
    /// Bytes for ssh.
    private let write: ([UInt8]) -> Void
    private let begun: (Place) -> Void

    private var cols: Int, rows: Int
    private var pane = ""
    /// The session was there already, with its history.
    private var isBack = false
    /// Not yet understood: the start of a mark, or of a line.
    private var rest: [UInt8] = []
    /// Typed after signing in, but before anything there could take it.
    private var held: [UInt8] = []
    /// What to do with the answer to each command, in the order they were sent.
    private var answers: [(([[UInt8]]) -> Void)?] = []
    private var block: (number: String, isOurs: Bool, lines: [[UInt8]])?

    init(cols: Int, rows: Int, print: @escaping ([UInt8]) -> Void, write: @escaping ([UInt8]) -> Void, begun: @escaping (Place) -> Void) {
        (self.cols, self.rows, self.print, self.write, self.begun) = (cols, rows, print, write, begun)
    }

    // MARK: - Starting

    private static let shellMark = "\u{1b}]7777;whir-far=shell\u{7}"
    private static let newMark = "\u{1b}]7777;whir-far=new\u{7}"
    private static let backMark = "\u{1b}]7777;whir-far=back\u{7}"
    /// How tmux says that control mode starts.
    private static let controlMark = "\u{1b}P1000p"
    private static let marks = [shellMark, newMark, backMark, controlMark].map { Array($0.utf8) }

    static func isName(_ name: String) -> Bool { Keeping.isName(name) }

    /// What to run over there. It is one argument of a shell that may be fish or
    /// csh, so there are no single quotes or backslashes inside it. It goes by
    /// its own socket and no config, which leaves your own tmux alone.
    static func script(session: String, cols: Int, rows: Int, ending: [String]) -> String? {
        guard isName(session), ending.allSatisfy(isName) else { return nil }
        func say(_ word: String) -> String { #"printf "%b" "\033]7777;whir-far=\#(word)\007""# }
        // Told that it is in tmux, a program would wrap what it says to the
        // terminal, and a tmux of your own would refuse to start. The shell is
        // started with the files that mark each command, if they could be
        // written over there.
        let shell = #"exec env -u TMUX -u TMUX_PANE TERM=xterm-256color COLORTERM=truecolor ${whir_start:-\$SHELL -l}"#
        let script = """
        PATH=$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin
        \(RemoteStartup.lines)\
        case "$(tmux -V 2>/dev/null)" in
        "tmux "[3-9]*|"tmux "[1-9][0-9]*|"tmux next-"*)
        \(ending.map { "tmux -L whir kill-session -t =whir-\($0) 2>/dev/null\n" }.joined())\
        if tmux -L whir has-session -t =whir-\(session) 2>/dev/null; then \(say("back")); else \(say("new")); fi
        exec tmux -u -L whir -f /dev/null -CC start-server ";" set -g history-limit 10000 ";" \
        set -g default-terminal xterm-256color ";" set -g default-command "\(shell)" ";" \
        new-session -A -D -s whir-\(session) -x \(cols) -y \(rows) ;;
        esac
        \(say("shell"))
        if [ -n "$whir_start" ]; then exec $whir_start; fi
        exec "$SHELL" -l
        """
        return "exec sh -c '\(script)'"
    }

    /// Pass on everything up to the mark that says what is there: ssh may have
    /// things to ask first.
    private func look() {
        while stage == .before, let escape = rest.firstIndex(of: 0x1b) {
            if escape > 0 { print(Array(rest[..<escape])) }
            rest.removeFirst(escape)
            if let mark = Self.marks.first(where: { rest.starts(with: $0) }) {
                rest.removeFirst(mark.count)
                switch String(decoding: mark, as: UTF8.self) {
                case Self.shellMark:
                    stage = .shell
                    begun(.shell)
                    write(held)
                    held = []
                case Self.backMark: isBack = true
                case Self.newMark: isBack = false
                default: attach()
                }
            } else if Self.marks.contains(where: { $0.starts(with: rest) }) {
                return
            } else {
                print([rest.removeFirst()])
            }
        }
        guard stage == .before || stage == .shell, !rest.isEmpty else { return }
        print(rest)
        rest = []
    }

    // MARK: - Bytes from ssh

    func read<Bytes: Collection>(_ bytes: Bytes) where Bytes.Element == UInt8 {
        if stage == .shell { return print(Array(bytes)) }
        rest.append(contentsOf: bytes)
        if stage == .before { look() }
        guard stage == .attaching || stage == .attached else { return }
        var start = 0
        // Together, or a busy program would be drawn a line at a time.
        var said: [UInt8] = []
        while let end = rest[start...].firstIndex(of: 0x0a) {
            var line = rest[start..<end]
            if line.last == 0x0d { line.removeLast() }
            start = end + 1
            take(line, &said)
            if stage == .over { break }
        }
        rest.removeFirst(start)
        if !said.isEmpty { print(said) }
    }

    private func take(_ line: ArraySlice<UInt8>, _ said: inout [UInt8]) {
        func words(_ count: Int) -> [String] {
            line.prefix(200).split(separator: 0x20, maxSplits: count, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        }
        if let open = block {
            if line.starts(with: "%end ".utf8) || line.starts(with: "%error ".utf8) {
                let end = words(3)
                if end[safe: 2] == open.number {
                    block = nil
                    guard open.isOurs, !answers.isEmpty else { return }
                    answers.removeFirst()?(end[0] == "%end" ? open.lines : [])
                    return
                }
            }
            block!.lines.append(Array(line))
        } else if line.starts(with: "%output ".utf8) {
            let parts = line.split(separator: 0x20, maxSplits: 2, omittingEmptySubsequences: false)
            // Until the screen has been put back, it is in there already.
            guard stage == .attached, parts.count == 3, String(decoding: parts[1], as: UTF8.self) == pane else { return }
            Self.unescape(parts[2], into: &said)
        } else if line.starts(with: "%begin ".utf8) {
            let start = words(4)
            guard start.count >= 4 else { return }
            block = (start[2], (Int(start[3]) ?? 0) & 1 == 1, [])
        } else if line.starts(with: "%exit".utf8) {
            stage = .over
        }
    }

    /// Control characters and backslashes come as three octal digits.
    static func unescape(_ bytes: ArraySlice<UInt8>, into out: inout [UInt8]) {
        var index = bytes.startIndex
        while index < bytes.endIndex {
            let byte = bytes[index]
            if byte == 0x5c, index + 3 < bytes.endIndex, bytes[(index + 1)...(index + 3)].allSatisfy({ (0x30...0x37).contains($0) }) {
                out.append(bytes[(index + 1)...(index + 3)].reduce(0) { $0 &<< 3 | ($1 - 0x30) })
                index += 4
            } else {
                out.append(byte)
                index += 1
            }
        }
    }

    // MARK: - Going back to what was there

    private func ask(_ command: String, _ answer: (([[UInt8]]) -> Void)? = nil) {
        answers.append(answer)
        write(Array((command + "\n").utf8))
    }

    private static let facts = [
        "pane_id", "history_size", "alternate_on", "cursor_x", "cursor_y", "alternate_saved_x", "alternate_saved_y", "cursor_flag",
        "keypad_cursor_flag", "keypad_flag", "mouse_standard_flag", "mouse_button_flag", "mouse_all_flag", "mouse_sgr_flag",
        "bracket_paste_flag", "scroll_region_upper", "scroll_region_lower",
    ]

    private func attach() {
        stage = .attaching
        // The size first: it moves what is on the screen.
        ask("refresh-client -C \(cols),\(rows)") { [weak self] _ in
            self?.ask("display-message -p '\(Self.facts.map { "#{\($0)}" }.joined(separator: ","))'") { [weak self] in self?.gather($0) }
        }
    }

    private func gather(_ answer: [[UInt8]]) {
        let values = String(decoding: answer.first ?? [], as: UTF8.self).split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard values.count == Self.facts.count, values[0].wholeMatch(of: #/%[0-9]+/#) != nil else { return write(Array("detach-client\n".utf8)) }
        let facts = Dictionary(uniqueKeysWithValues: zip(Self.facts, values.map { Int($0) ?? 0 }))
        pane = values[0]
        let capture = "capture-pane -p -e -q -J -t \(pane)"
        var before: [[UInt8]] = []
        if facts["history_size"]! > 0 { ask("\(capture) -S - -E -1") { before = $0 } }
        // Under a program that has the whole screen is the one it left.
        if facts["alternate_on"]! == 1 { ask("\(capture) -a") { before += $0 } }
        ask(capture) { [weak self] in self?.show(before, $0, facts) }
    }

    private func show(_ before: [[UInt8]], _ screen: [[UInt8]], _ facts: [String: Int]) {
        var text = ""
        var out: [UInt8] = []
        func flush() { out += Array(text.utf8); text = "" }
        func lines(_ all: [[UInt8]]) { flush(); out += all.joined(separator: [0x0d, 0x0a]) }
        func go(_ x: String, _ y: String) { text += "\u{1b}[\(facts[y]! + 1);\(facts[x]! + 1)H" }
        // Its own history takes the place of what was here. A new one starts
        // under that, which is all there is left of the last.
        text += isBack ? "\u{1b}[H\u{1b}[2J\u{1b}[3J" : "\u{1b}[22J\u{1b}[H"
        if facts["alternate_on"]! == 1 {
            lines(before)
            go("alternate_saved_x", "alternate_saved_y")
            text += "\u{1b}[0m\u{1b}[?1049h\u{1b}[H"
            lines(screen)
        } else {
            lines(before + screen)
        }
        text += "\u{1b}[0m"
        if facts["scroll_region_upper"]! > 0 || facts["scroll_region_lower"]! < rows - 1 {
            text += "\u{1b}[\(facts["scroll_region_upper"]! + 1);\(facts["scroll_region_lower"]! + 1)r"
        }
        go("cursor_x", "cursor_y")
        for (fact, mode) in [
            ("keypad_cursor_flag", 1), ("mouse_standard_flag", 1000), ("mouse_button_flag", 1002), ("mouse_all_flag", 1003),
            ("mouse_sgr_flag", 1006), ("bracket_paste_flag", 2004),
        ] where facts[fact] == 1 { text += "\u{1b}[?\(mode)h" }
        if facts["keypad_flag"] == 1 { text += "\u{1b}=" }
        if facts["cursor_flag"] == 0 { text += "\u{1b}[?25l" }
        flush()
        stage = .attached
        begun(.tmux)
        print(out)
        let waiting = held
        held = []
        type(waiting)
    }

    // MARK: - Bytes from you

    /// `isSignedIn` is whether ssh has stopped asking things itself.
    func type<Bytes: Collection>(_ bytes: Bytes, isSignedIn: @autoclosure () -> Bool = true) where Bytes.Element == UInt8 {
        switch stage {
        case .shell: write(Array(bytes))
        case .before: if isSignedIn() { held += bytes } else { write(Array(bytes)) }
        case .attaching: held += bytes
        case .over: break
        case .attached:
            var left = Array(bytes)[...]
            while !left.isEmpty {
                let some = left.prefix(256)
                left = left.dropFirst(256)
                ask("send-keys -t \(pane) -H " + some.map { String($0, radix: 16) }.joined(separator: " "))
            }
        }
    }

    func resize(cols: Int, rows: Int) {
        guard (cols, rows) != (self.cols, self.rows) else { return }
        (self.cols, self.rows) = (cols, rows)
        if stage == .attaching || stage == .attached { ask("refresh-client -C \(cols),\(rows)") }
    }

    /// Closing the pane ends what is in it. False if there is nothing to tell.
    func end() -> Bool {
        guard stage == .attaching || stage == .attached else { return false }
        ask("kill-session")
        return true
    }
}
