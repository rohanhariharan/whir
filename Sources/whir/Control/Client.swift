import Foundation

/// `jet <command>`: send it to the app, print the answer, exit with its status.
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
            print(words.dropFirst().first == "browser" ? browserHelp : words.dropFirst().first == "json" ? jsonHelp : help)
            return 0
        case "resume" where words.count == 2:
            return fail(Resume.run(words[1]), 1)
        case "version", "--version", "-v":
            return showVersion(json: json != nil)
        case "doctor":
            return Doctor.run(json: json != nil)
        case "box":
            return BoxCommand.run(Array(words.dropFirst()), json: json != nil)
        // What only the app can do goes to it, like any other command.
        case "gbox" where !["do", "snapshot", "setup"].contains(words.dropFirst().first ?? ""):
            return GBoxCommand.run(Array(words.dropFirst()), json: json != nil)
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
            pane: Control.value(Control.paneVariable),
            input: wantsInput ? String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) : nil
        )
        signal(SIGPIPE, SIG_IGN)
        guard let fd = Control.connect(to: Control.socketPath) else { return fail("Jet isn't running\ntry: open Jet, then run this again", 1) }
        defer { close(fd) }
        guard var line = try? JSONEncoder().encode(request) else { return 1 }
        line.append(0x0a)
        guard Control.write(line, to: fd) else { return fail(Self.gone, 1) }
        var rest = Data(), last: ControlResponse?
        while last == nil {
            guard let answer = Control.readLine(from: fd, limit: 256 * 1024 * 1024, rest: &rest),
                  let response = try? JSONDecoder().decode(ControlResponse.self, from: answer)
            else { return fail(Self.gone, 1) }
            guard response.more == true else { last = response; break }
            // Straight out, for whoever is at the other end of a pipe. They may
            // have heard enough.
            guard Control.write(Data((json != nil ? (response.json ?? "{}") + "\n" : response.text).utf8), to: STDOUT_FILENO) else { return 0 }
        }
        guard let response = last else { return 1 }
        // It has said all it had to, a line at a time.
        if words.first == "events", response.error == nil { return response.status }

        if let error = response.error {
            // In parts if the app sent it so; an older one sends only the words.
            if json != nil {
                let plain = (try? JSONEncoder().encode(["error": error])).map { String(decoding: $0, as: UTF8.self) }
                print(response.json ?? plain ?? "{}")
            }
            return fail(error, response.status)
        }
        let text = json != nil ? response.json ?? "{}" : response.text
        if !text.isEmpty { print(text) }
        if let note = response.note { FileHandle.standardError.write(Data("jet: \(note)\n".utf8)) }
        return response.status
    }

    private static let gone = "Jet closed before answering: it quit or crashed while working on this\ntry: open Jet again, then `jet doctor`"

    /// One question, for the commands that mostly look around by themselves.
    static func ask(_ words: [String], at path: String = Control.socketPath) -> ControlResponse? {
        signal(SIGPIPE, SIG_IGN)
        guard let fd = Control.connect(to: path) else { return nil }
        defer { close(fd) }
        var patience = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        guard var line = try? JSONEncoder().encode(ControlRequest(arguments: words, directory: "/")) else { return nil }
        line.append(0x0a)
        guard Control.write(line, to: fd), let answer = Control.readLine(from: fd, limit: 1 << 20) else { return nil }
        return try? JSONDecoder().decode(ControlResponse.self, from: answer)
    }

    /// This copy's. A bare build has none.
    static var version: [String: Any] {
        // Run through its link, the main bundle is the link's folder.
        let info = Bundle(for: TaskLog.self).infoDictionary ?? [:]
        var json: [String: Any] = ["version": info["CFBundleShortVersionString"] as? String ?? "development"]
        if let build = info["CFBundleVersion"] as? String { json["build"] = build }
        return json
    }

    static func name(of version: [String: Any]) -> String {
        let number = version["version"] as? String ?? "an older version"
        return (version["build"] as? String).map { "\(number) (\($0))" } ?? number
    }

    static func object(_ response: ControlResponse?) -> [String: Any]? {
        (response?.json).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    static func printJSON(_ value: Any) {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        print(String(decoding: data, as: UTF8.self))
    }

    private static func showVersion(json wantsJSON: Bool) -> Int32 {
        let running = object(ask(["status"])).map { $0.filter { ["version", "build"].contains($0.key) } }
        if wantsJSON {
            printJSON(running.map { version.merging(["running": $0]) { $1 } } ?? version)
        } else {
            print("jet \(name(of: version))")
            if let running, name(of: running) != name(of: version) { print("running: \(name(of: running))") }
        }
        return 0
    }

    private static func fail(_ message: String, _ status: Int32) -> Int32 {
        FileHandle.standardError.write(Data("jet: \(message)\n".utf8))
        return status
    }

    static var guide: String {
        Bundle.module.url(forResource: "guide", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    /// Where Claude Code and OpenCode look for skills; other agents take a
    /// folder of their own.
    static let skillFolder = "~/.claude/skills"

    static func skillFile(in folder: String) -> URL {
        URL(fileURLWithPath: (folder as NSString).expandingTildeInPath).appendingPathComponent("jet/SKILL.md")
    }

    static func installSkill(at file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try guide.write(to: file, atomically: true, encoding: .utf8)
        // The one installed under the old name would say the same twice.
        let old = file.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("whir")
        let skill = old.appendingPathComponent("SKILL.md")
        if let text = try? String(contentsOf: skill, encoding: .utf8), text.contains("\nname: whir\n"), text.contains("Whir") {
            try? FileManager.default.removeItem(at: skill)
            rmdir(old.path)
        }
    }

    private static func skill(_ words: [String]) -> Int32 {
        guard words.first == "install", words.count <= 2 else { return fail("say `jet skill install [folder]`", 2) }
        let file = skillFile(in: words.dropFirst().first ?? skillFolder)
        do { try installSkill(at: file) } catch { return fail("could not write \(file.path): \(error.localizedDescription)", 1) }
        print(file.path)
        return 0
    }

    static let help = """
    jet                        start the app
    jet <command> [--json]     control the one that is running

    Panes are called p1, p2 and so on. In a pane, $JET_PANE is its own name, and
    commands that can do without a pane use it.

      list                                  every workspace, session and pane
      split [right|down] [-- command]       open a pane where there is room; prints its name
            --pane p1  --cwd folder  --on computer  --box name  --shell fish  --focus
      open <file>                           show a file, kept up to date; prints the pane
            --right|--down  --pane p1  --focus
      diff [branch or commit]               show what has changed, kept up to date; prints the pane
            --right|--down  --pane p1  --focus
      new [-- command]                      open a session in the background
            --workspace name  --new-workspace name  --cwd folder  --on computer
            --shell fish  --focus
      bg -- command                         run it out of sight; prints its pane
            --name words  --cwd folder  --notify
      bg                                    what is running there, and how the last ten ended
      log <pane>                            the file with everything it printed, kept for a week
      send <pane> <text|-> [--enter]        type text; - reads it from a pipe
      key <pane> <key>...                   enter, up, escape, ctrl-c, shift-tab, f5 ...
      read <pane> [--lines n | --all]       the screen, or further back
            --last                          only what the last command printed
      wait <pane> [--timeout seconds]       until it is done or needs an answer
            --text words  --quiet seconds  --exit
      wait --any [pane...]                  the first of these; with none, of what you put in
                                            the background, telling you about each once
      follow <pane> [--lines n]             print what it prints until it is done
            --timeout seconds
      events [pane...]                      a line for everything that happens, as it does
            --timeout seconds
      worktree new <branch> [-- command]    a copy of the project on its own branch; prints a pane
            --from branch  --box  --focus
      worktree                              every copy, and what isn't merged yet
      worktree merge [branch]               into the branch it came from
      worktree remove <branch>              if nothing would be lost
            --discard
      box                                   Linux VMs with one folder inside; see jet box help
      gbox                                  graphical boxes, computers with a screen; see jet gbox help
      screenshot [pane] [file.png]          prints where it was saved
      focus <pane>|left|right|up|down       move the keyboard
      focus waiting                         go to the next agent that needs an answer
      resize [pane] <percent>               its share of the split it is in
      close [pane]

      browser open <address>                open a page beside this pane
      browser <command>                     see `jet help browser`

      tab new|next|close     workspace new     sidebar     settings [page]
      version     doctor                    what is installed, and whether it all works
      guide                                 how an agent should use all this
      skill install [folder]                save that guide where Claude Code finds it

    `jet help json` says what --json prints.

    Exit codes: 0 done, 1 failed, 2 not understood, 3 ran out of time.
    """

    static let jsonHelp = """
    With --json each command prints one value. Keys marked ? are left out when there
    is nothing to say. Times are seconds since 1970. An error prints {"error"}.

      split, new, open, diff, worktree new    {pane, ...}
      bg -- command    {pane, command, name?, logPath?}
      bg               [{pane, command, name?, logPath?, directory, started, ended?,
                         state, message?, exitCode?}]
                       state: running, waiting, finished, failed
      wait             {pane, state, message?, exitCode?}, and for a background task
                       command, name? and logPath?
                       state: finished, failed, waiting, idle, running, closed
      follow           a line of {pane, text} for each piece, then what wait prints
      events           a line for each: {event, pane, time, ...}
                       opened {kind, title, directory}   closed   focused
                       state {state, message?}   program {program?}
                       command {exitCode?}, when one ends in a shell that says
      read             {pane, text}, and with --last command? and exitCode?
      log              {pane, logPath}
      list             [{id, name, sessions: [{id, visible, panes: [{id, kind, title,
                         directory, state, focused, message?, program?, url?, file?,
                         command?, name?, logPath?}]}]}]
                       the workspace "background" holds the tasks
      version          {version, build?, running?: {version, build?}}
      doctor           [{ok, text}]
    """

    static let browserHelp = """
    jet browser <command> [pane] ...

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
      ads [on|off]                      block ads in this pane, or let them through
      wait --change [element]           until what it says changes; numbers alone don't
                                        count unless you name the element
      eval <javascript|-> [--timeout seconds]
      console [--clear]                 what this page printed, and its errors
      do <step> , <step> ...            several in one go, stopping at the first that
                                        fails. A step is goto, back, forward, reload,
                                        click, hover, fill, select, type, press or wait,
                                        with a comma on its own between them

    With an action:
      --snapshot    show the page afterwards
      --accept      answer yes to questions the page asks; otherwise they get no
    """
}
