import Foundation

/// `whir <command>`: send it to the app, print the answer, exit with its status.
enum Client {
    static func run(_ words: [String]) -> Int32 {
        var words = words
        // Everything after `--` belongs to someone else's command.
        let end = words.firstIndex(of: "--") ?? words.count
        var json = words[..<end].firstIndex(of: "--json")
        // Further along it belongs to the command being run.
        if words.first == "bg", end == words.count, json != 1 { json = nil }
        json.map { _ = words.remove(at: $0) }

        switch words.first {
        case "help", "--help", "-h":
            print(words.dropFirst().first == "browser" ? browserHelp : help)
            return 0
        case "guide":
            print(guide)
            return 0
        case "skill":
            return skill(Array(words.dropFirst()))
        default:
            if words.contains("--help") {
                print(words.first == "browser" ? browserHelp : help)
                return 0
            }
        }

        // The app waits for nothing it wasn't asked to read.
        let wantsInput = words.contains("-")
        let request = ControlRequest(
            arguments: words,
            directory: FileManager.default.currentDirectoryPath,
            pane: ProcessInfo.processInfo.environment[Control.paneVariable],
            input: wantsInput ? String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) : nil
        )
        signal(SIGPIPE, SIG_IGN)
        guard let fd = Control.connect(to: Control.socketPath) else { return fail("Whir isn't running", 1) }
        defer { close(fd) }
        guard var line = try? JSONEncoder().encode(request) else { return 1 }
        line.append(0x0a)
        guard Control.write(line, to: fd), let answer = Control.readLine(from: fd, limit: 256 * 1024 * 1024),
              let response = try? JSONDecoder().decode(ControlResponse.self, from: answer)
        else { return fail("Whir closed before answering", 1) }

        if let error = response.error {
            if json != nil, let data = try? JSONEncoder().encode(["error": error]) { print(String(decoding: data, as: UTF8.self)) }
            return fail(error, response.status)
        }
        let text = json != nil ? response.json ?? "{}" : response.text
        if !text.isEmpty { print(text) }
        if let note = response.note { FileHandle.standardError.write(Data("whir: \(note)\n".utf8)) }
        return response.status
    }

    private static func fail(_ message: String, _ status: Int32) -> Int32 {
        FileHandle.standardError.write(Data("whir: \(message)\n".utf8))
        return status
    }

    static var guide: String {
        Bundle.module.url(forResource: "guide", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    /// Where Claude Code and OpenCode look for skills; other agents take a
    /// folder of their own.
    static let skillFolder = "~/.claude/skills"

    static func skillFile(in folder: String) -> URL {
        URL(fileURLWithPath: (folder as NSString).expandingTildeInPath).appendingPathComponent("whir/SKILL.md")
    }

    static func installSkill(at file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try guide.write(to: file, atomically: true, encoding: .utf8)
    }

    private static func skill(_ words: [String]) -> Int32 {
        guard words.first == "install", words.count <= 2 else { return fail("say `whir skill install [folder]`", 2) }
        let file = skillFile(in: words.dropFirst().first ?? skillFolder)
        do { try installSkill(at: file) } catch { return fail("could not write \(file.path): \(error.localizedDescription)", 1) }
        print(file.path)
        return 0
    }

    static let help = """
    whir                        start the app
    whir <command> [--json]     control the one that is running

    Panes are called p1, p2 and so on. In a pane, $WHIR_PANE is its own name, and
    commands that can do without a pane use it.

      list                                  every workspace, session and pane
      split [right|down] [-- command]       open a pane where there is room; prints its name
            --pane p1  --cwd folder  --focus
      open <file>                           show a file, kept up to date; prints the pane
            --right|--down  --pane p1  --focus
      diff [branch or commit]               show what has changed, kept up to date; prints the pane
            --right|--down  --pane p1  --focus
      new [-- command]                      open a session in the background
            --workspace name  --new-workspace name  --cwd folder  --focus
      bg -- command                         run it out of sight; prints its pane
            --name words  --cwd folder
      bg                                    what is running there, and how the rest ended
      send <pane> <text|-> [--enter]        type text; - reads it from a pipe
      key <pane> <key>...                   enter, up, escape, ctrl-c, shift-tab, f5 ...
      read <pane> [--lines n | --all]       the screen, or further back
      wait <pane> [--timeout seconds]       until it is done or needs an answer
            --text words  --quiet seconds  --exit
      worktree new <branch> [-- command]    a copy of the project on its own branch; prints a pane
            --from branch  --focus
      worktree                              every copy, and what isn't merged yet
      worktree merge [branch]               into the branch it came from
      worktree remove <branch>              if nothing would be lost
            --discard
      screenshot [pane] [file.png]          prints where it was saved
      focus <pane>|left|right|up|down       move the keyboard
      focus waiting                         go to the next agent that needs an answer
      resize [pane] <percent>               its share of the split it is in
      close [pane]

      browser open <address>                open a page beside this pane
      browser <command>                     see `whir help browser`

      tab new|next|close     workspace new     sidebar     settings
      guide                                 how an agent should use all this
      skill install [folder]                save that guide where Claude Code finds it

    Exit codes: 0 done, 1 failed, 2 not understood, 3 ran out of time.
    """

    static let browserHelp = """
    whir browser <command> [pane] ...

    The pane can be left out when one browser is open in this session. An element is
    a ref from `snapshot`, such as e4, or a CSS selector.

      open [address] [--right|--down] [--pane p1] [--focus]    prints the new pane's name
      goto <address>     back     forward     reload
      snapshot [--interactive]          the page as an outline, with refs
      text [element]                    everything readable
      click <element>     hover <element>
      fill <element> <text|->           replace what is in a field
      select <element> <choice>
      type <text|->                     add text where the cursor is
      press <key>                       enter, tab, escape, down, cmd-a ...
      scroll up|down|top|bottom|<element>
      wait [--text words] [--element x] [--gone x] [--url part] [--timeout seconds]
      eval <javascript|-> [--timeout seconds]
      console [--clear]                 what this page printed, and its errors

    With an action:
      --snapshot    show the page afterwards
      --accept      answer yes to questions the page asks; otherwise they get no
    """
}
