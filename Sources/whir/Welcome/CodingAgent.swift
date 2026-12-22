import Foundation

/// A coding agent Jet knows how to introduce itself to.
struct CodingAgent: Identifiable, Equatable {
    let name: String
    let command: String
    /// What it reads before every conversation, from the home folder.
    let instructions: String

    var id: String { command }

    static let known = [
        CodingAgent(name: "Claude Code", command: "claude", instructions: ".claude/CLAUDE.md"),
        CodingAgent(name: "OpenCode", command: "opencode", instructions: ".config/opencode/AGENTS.md"),
        CodingAgent(name: "Codex", command: "codex", instructions: ".codex/AGENTS.md"),
        CodingAgent(name: "Gemini CLI", command: "gemini", instructions: ".gemini/GEMINI.md"),
        CodingAgent(name: "Amp", command: "amp", instructions: ".config/amp/AGENTS.md"),
        CodingAgent(name: "Droid", command: "droid", instructions: ".factory/AGENTS.md"),
        CodingAgent(name: "Copilot CLI", command: "copilot", instructions: ".copilot/copilot-instructions.md"),
    ]

    /// How the request starts, which is enough to find it on a screen.
    static let opening = "Add a short note to"

    /// What Jet types for you. One line under 150 characters: given more,
    /// agents show "Pasted text" in its place, and nobody could read it first.
    var request: String {
        "\(Self.opening) \(shownFile): when JET_PANE is set, I'm in Jet, so run `jet guide` to learn how to use it."
    }

    var shownFile: String { "~/" + instructions }

    static var home = NSHomeDirectory()

    /// Its file already mentions Jet.
    var knowsWhir: Bool {
        guard let text = try? String(contentsOfFile: Self.home + "/" + instructions, encoding: .utf8) else { return false }
        return text.contains("jet guide") || text.contains("JET_PANE") || text.contains("whir guide") || text.contains("WHIR_PANE")
    }

    // MARK: - Finding them

    func isInstalled(in folders: [String]) -> Bool {
        folders.contains { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0 + "/" + command) }
    }

    /// An app opened from Finder isn't told where your programs are, but your
    /// shell knows, and panes run the same one.
    static func searchPath() async -> [String] {
        let environment = ProcessInfo.processInfo.environment
        let own = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let shell = Tool(url: URL(fileURLWithPath: TerminalSession.shell))
        let answer = await shell.run(["-lic", "/usr/bin/env"], in: NSHomeDirectory(), limit: 1 << 20, timeout: 4)
        // Startup files can print anything, so only the last one counts.
        let line = answer.text.split(separator: "\n").last { $0.hasPrefix("PATH=") }
        return (line.map { $0.dropFirst(5).split(separator: ":").map(String.init) } ?? []) + own
    }
}
