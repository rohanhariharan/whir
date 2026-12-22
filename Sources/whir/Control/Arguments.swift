import Foundation

/// Why a command didn't work. The status is the exit code, so a script can tell
/// a wait that ran out from one that went wrong.
struct CommandError: Error {
    enum Status: Int32 {
        case failed = 1
        case usage = 2
        case timeout = 3
        /// The page went away while it was being worked on.
        case interrupted = 4
    }

    var message: String
    var status: Status
    /// What was there instead.
    var found: String?
    /// What to try next.
    var hint: String?
    /// Which step of several it was.
    var step: Int?

    /// All of it, for a person to read.
    var report: String {
        [message, found, hint.map { "try: \($0)" }].compactMap { $0 }.joined(separator: "\n")
    }

    /// The same in parts, for a program.
    var parts: [String: Any] {
        var parts: [String: Any] = ["error": message]
        parts["found"] = found
        parts["try"] = hint
        parts["step"] = step
        return parts
    }

    init(_ message: String, status: Status = .failed) {
        self.message = message
        self.status = status
    }
}

/// The words of a command, taken one at a time. Whatever is left at the end was
/// not understood, and saying so beats ignoring a misspelt option.
struct Arguments {
    private var words: [String]
    /// Everything after `--`, untouched.
    private(set) var tail: [String]?

    init(_ list: [String]) {
        if let end = list.firstIndex(of: "--") {
            words = Array(list[..<end])
            tail = Array(list[(end + 1)...])
        } else {
            words = list
        }
    }

    mutating func flag(_ name: String) -> Bool {
        guard let index = words.firstIndex(of: name) else { return false }
        words.remove(at: index)
        return true
    }

    mutating func option(_ name: String) throws -> String? {
        guard let index = words.firstIndex(where: { $0 == name || $0.hasPrefix(name + "=") }) else { return nil }
        let word = words.remove(at: index)
        if word != name { return String(word.dropFirst(name.count + 1)) }
        guard words.indices.contains(index) else { throw CommandError("\(name) needs a value", status: .usage) }
        return words.remove(at: index)
    }

    mutating func number(_ name: String) throws -> Double? {
        guard let text = try option(name) else { return nil }
        guard let value = Double(text), value >= 0, value.isFinite else {
            throw CommandError("\(name) needs a number, not '\(text)'", status: .usage)
        }
        return value
    }

    mutating func next() -> String? { words.isEmpty ? nil : words.removeFirst() }

    mutating func next(_ what: String) throws -> String {
        guard let word = next() else { throw CommandError("say which \(what)", status: .usage) }
        return word
    }

    /// A pane, if that is what comes next.
    mutating func nextPane() -> String? {
        guard let word = words.first, word.range(of: #"^p\d+$"#, options: .regularExpression) != nil else { return nil }
        return words.removeFirst()
    }

    /// The rest as commands one after another, with a comma on its own between
    /// them.
    mutating func steps() -> [[String]] {
        let all = words + (tail.map { ["--"] + $0 } ?? [])
        words = []
        tail = nil
        return all.split(separator: ",").map(Array.init)
    }

    /// The rest as one piece of text. An option nobody asked for is a mistake
    /// here too; text that looks like one goes after `--`.
    mutating func text() throws -> String? {
        if let stray = words.first(where: { $0.hasPrefix("--") }) { throw Self.unknown(stray) }
        let all = words + (tail ?? [])
        words = []
        tail = nil
        return all.isEmpty ? nil : all.joined(separator: " ")
    }

    /// What is left, if none of it could be taken for an option of ours.
    mutating func plainWords() -> [String]? {
        guard tail == nil, !words.isEmpty, !words.contains(where: { $0.hasPrefix("-") }) else { return nil }
        defer { words = [] }
        return words
    }

    func finish(_ advice: String) throws {
        if !words.isEmpty || tail != nil { throw CommandError(advice, status: .usage) }
    }

    func finish() throws {
        if let stray = words.first { throw Self.unknown(stray) }
        if let stray = tail?.first { throw Self.unknown(stray) }
    }

    /// `-- npm test` is a command. One word is already a line of shell; several
    /// are quoted so they arrive as they were given.
    mutating func command() -> String? {
        guard let words = tail, !words.isEmpty else { return nil }
        tail = nil
        return words.count == 1 ? words[0] : words.map(TerminalView.quoted).joined(separator: " ")
    }

    private static func unknown(_ word: String) -> CommandError {
        CommandError("didn't understand '\(word)'; see `jet help`", status: .usage)
    }
}
