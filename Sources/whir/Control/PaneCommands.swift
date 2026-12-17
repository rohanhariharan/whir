import AppKit

extension CommandRunner {
    /// Nil for a command that isn't one of these.
    func pane(_ name: String, _ arguments: inout Arguments, _ call: Call) async throws -> Reply? {
        switch name {
        case "list": return try list(&arguments, call)
        case "split", "panel": return try split(&arguments, call)
        case "open": return try await open(&arguments, call)
        case "diff": return try await diff(&arguments, call)
        case "new": return try new(&arguments, call)
        case "bg": return try background(&arguments, call)
        case "tab", "workspace", "sidebar", "settings": return try window(name, &arguments)
        case "send": return try await send(&arguments, call)
        case "key": return try await key(&arguments, call)
        case "read": return try read(&arguments, call)
        case "wait": return try await wait(&arguments, call)
        case "focus": return try focus(&arguments)
        case "resize": return try resize(&arguments, call)
        case "close": return try close(&arguments, call)
        case "screenshot": return try await screenshot(&arguments, call)
        default: return nil
        }
    }

    // MARK: - What there is

    private func state(of panel: PanelView) -> (name: String, message: String) {
        if let browser = panel.browser {
            if let failure = browser.failure { return ("failed", failure.components(separatedBy: "\n")[0]) }
            return (browser.web.isLoading ? "loading" : "idle", "")
        }
        if let project = panel.project { return project.problem.map { ("failed", $0) } ?? ("idle", "") }
        if let reader = panel.reader { return reader.problem.map { ("failed", $0) } ?? ("idle", "") }
        guard let terminal = panel.terminal else { return ("idle", "") }
        if let activity = terminal.activity {
            let names: [AgentState: String] = [
                .working: "working", .blocked: "waiting", .done: "finished", .error: "failed", .idle: "idle",
            ]
            return (names[activity.state]!, activity.message)
        }
        if terminal.isSettled == true { return ("idle", "") }
        return (terminal.isReporting ? "idle" : "running", "")
    }

    private func list(_ arguments: inout Arguments, _ call: Call) throws -> Reply {
        try arguments.finish()
        var lines: [String] = []
        var json: [[String: Any]] = []

        // Tasks come last, in the same shape, so a program reading this finds them.
        let shelved = tabs.tasks.compactMap(\.shelf)
        let groups = tabs.workspaces.map { (id: $0.id, name: $0.name, sessions: $0.sessions) }
            + (shelved.isEmpty ? [] : [(id: "background", name: "", sessions: shelved)])
        for workspace in groups {
            lines.append(workspace.name.isEmpty ? workspace.id : "\(workspace.id)  \(workspace.name)")
            var sessions: [[String: Any]] = []
            for session in workspace.sessions {
                let visible = session === tabs.current
                if workspace.id != "background" { lines.append("  \(session.id)\(visible ? "  (on screen)" : "")") }
                var panes: [[String: Any]] = []
                for panel in session.allPanels() {
                    let (state, message) = state(of: panel)
                    let directory = panel.content.workingDirectory ?? ""
                    var entry: [String: Any] = [
                        "id": panel.id, "kind": panel.kind, "title": panel.content.title,
                        "directory": directory, "state": state, "focused": visible && panel === session.focused,
                    ]
                    if !message.isEmpty { entry["message"] = message }
                    if let program = panel.terminal?.session.foregroundProgram() { entry["program"] = program }
                    if let browser = panel.browser { entry["url"] = browser.address }
                    if let reader = panel.reader { entry["file"] = reader.file.path }
                    if let task = tabs.task(of: panel) { entry["command"] = task.command }
                    panes.append(entry)

                    var words = ["    \(panel.id)"]
                    if let browser = panel.browser {
                        words += ["browser", browser.address.isEmpty ? "(empty)" : browser.address]
                        if browser.failure == nil, !browser.address.isEmpty { words.append(browser.title) }
                    } else if let project = panel.project {
                        words += ["project", ((project.repository?.root ?? project.folder) as NSString).abbreviatingWithTildeInPath]
                    } else if let reader = panel.reader {
                        words += ["document", (reader.file.path as NSString).abbreviatingWithTildeInPath]
                    } else if panel.welcome != nil {
                        words.append("welcome")
                    } else {
                        words.append(entry["program"] as? String ?? panel.terminal?.session.shellName ?? "shell")
                        words.append((directory as NSString).abbreviatingWithTildeInPath)
                    }
                    if panel.terminal != nil || state != "idle" { words.append(message.isEmpty ? state : "\(state): \(message)") }
                    if panel.id == call.request.pane { words.append("(this pane)") }
                    lines.append(words.joined(separator: "  "))
                }
                sessions.append(["id": session.id, "visible": visible, "panes": panes])
            }
            json.append(["id": workspace.id, "name": workspace.name, "sessions": sessions])
        }
        return Reply(text: lines.joined(separator: "\n"), json: json)
    }

    // MARK: - Opening

    private func directory(_ arguments: inout Arguments, _ call: Call) throws -> String? {
        guard let path = try arguments.option("--cwd") else { return nil }
        let url = call.url(forPath: path)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw CommandError("there is no folder at \(url.path)")
        }
        return url.path
    }

    private func axis(_ word: String) throws -> SplitNodeView.Axis {
        switch word {
        case "right", "horizontal": return .horizontal
        case "down", "vertical": return .vertical
        default: throw CommandError("split right or down, not '\(word)'", status: .usage)
        }
    }

    /// For a caller that didn't say where. It can't see the window, and would
    /// otherwise halve its own pane again and again.
    func findRoom(_ target: inout Place) -> SplitNodeView.Axis {
        let room = target.session.room(beside: target.panel)
        target.panel = room.panel
        return room.axis
    }

    private func split(_ arguments: inout Arguments, _ call: Call) throws -> Reply {
        var target = try stage(arguments.option("--pane").map(place) ?? here(call))
        let directory = try directory(&arguments, call) ?? target.panel.content.workingDirectory
        let focus = arguments.flag("--focus")
        let command = arguments.command()
        let side = try arguments.next().map(axis)
        try arguments.finish()
        let axis = side ?? findRoom(&target)

        let terminal = TerminalView(directory: directory)
        guard let fresh = target.session.split(target.panel, axis: axis, content: terminal, focus: false) else {
            throw CommandError("could not split \(target.panel.id)")
        }
        if focus { tabs.reveal(fresh, in: target.session) }
        if let command { terminal.run(command) }
        return Reply(text: fresh.id, json: ["pane": fresh.id, "session": target.session.id])
    }

    /// Run something out of sight, or say how everything there is doing.
    private func background(_ arguments: inout Arguments, _ call: Call) throws -> Reply {
        var directory = call.request.directory, name: String?, command: (line: String, shown: String)?
        if let words = arguments.tail, let line = arguments.command() {
            if let given = try self.directory(&arguments, call) { directory = given }
            name = try arguments.option("--name").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            command = (line, words.joined(separator: " "))
            try arguments.finish()
        } else if let words = arguments.plainWords() {
            command = (words.map(TerminalView.quoted).joined(separator: " "), words.joined(separator: " "))
        } else {
            try arguments.finish("put `--` before the command: whir bg -- npm run dev")
        }

        guard let command else {
            let all = tabs.tasks.map { task -> (line: String, json: [String: Any]) in
                var json: [String: Any] = [
                    "pane": task.panel.id, "command": task.command, "started": Int(task.started.timeIntervalSince1970),
                    "directory": task.terminal.workingDirectory ?? "",
                ]
                let state: String
                switch task.state {
                case .running: (state, json["state"]) = ("running", "running")
                case .done: (state, json["state"]) = ("finished", "finished")
                case let .waiting(message): (state, json["state"], json["message"]) = ("waiting: \(message)", "waiting", message)
                case let .failed(code): (state, json["state"]) = (code.map { "failed: exit code \($0)" } ?? "failed", "failed")
                }
                if let name = task.name { json["name"] = name }
                if let ended = task.ended { json["ended"] = Int(ended.timeIntervalSince1970) }
                if task.ended != nil, let code = task.terminal.exitCode { json["exitCode"] = Int(code) }
                return ("\(task.panel.id)  \(state)  \(task.time)  \(task.name.map { "\($0)  " } ?? "")\(task.command)", json)
            }
            return Reply(text: all.map(\.line).joined(separator: "\n"), json: all.map(\.json))
        }
        guard command.line.contains(where: { !$0.isWhitespace }) else { throw CommandError("say what to run", status: .usage) }
        let task = tabs.runInBackground(
            command.line, command: Self.oneLine(command.shown), name: name.map(Self.oneLine).flatMap { $0.isEmpty ? nil : $0 }, directory: directory
        )
        return Reply(text: task.panel.id, json: ["pane": task.panel.id])
    }

    /// For a row in the sidebar, where a name must not act up.
    private static func oneLine(_ text: String) -> String {
        let plain = text.unicodeScalars.map { scalar -> Character in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return " "
            default: return Character(scalar)
            }
        }
        return String(String(plain).split(separator: " ").joined(separator: " ").prefix(300))
    }

    /// Show a document to the person. The caller can read the file itself.
    private func open(_ arguments: inout Arguments, _ call: Call) async throws -> Reply {
        var target = try stage(arguments.option("--pane").map(place) ?? here(call))
        let focus = arguments.flag("--focus")
        let side: SplitNodeView.Axis? = arguments.flag("--down") ? .vertical : arguments.flag("--right") ? .horizontal : nil
        let name = try arguments.next("file")
        try arguments.finish()

        let file = call.url(forPath: name)
        guard FileManager.default.fileExists(atPath: file.path) else {
            let isAddress = BrowserView.url(from: name, directory: nil, searching: false).map { !$0.isFileURL } ?? false
            throw CommandError(
                isAddress && !ReaderView.reads(file)
                    ? "'\(name)' is a web address; use `whir browser open \(name)`" : "there is no file at \(file.path)"
            )
        }
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder)
        if isFolder.boolValue { throw CommandError("\(file.lastPathComponent) is a folder") }
        _ = try ReaderView.text(of: file)

        // Asked for again, it is the same document, not another pane.
        let fresh: PanelView
        if let open = target.session.allPanels().first(where: { $0.reader?.file == file }) {
            fresh = open
            open.reader?.refresh()
        } else {
            let axis = side ?? findRoom(&target)
            let reader = ReaderView(file: file, directory: target.panel.content.workingDirectory)
            guard let made = target.session.split(target.panel, axis: axis, content: reader, focus: false) else {
                throw CommandError("could not open it beside \(target.panel.id)")
            }
            fresh = made
        }
        if focus { tabs.reveal(fresh, in: target.session) }
        let reader = fresh.reader!
        try await poll(every: 0.05, timeout: 10, call) { reader.isSettled ? () : nil }
        return Reply(text: fresh.id, json: ["pane": fresh.id, "file": file.path])
    }

    /// Show the person what has changed. The caller can ask git.
    private func diff(_ arguments: inout Arguments, _ call: Call) async throws -> Reply {
        let target = try stage(arguments.option("--pane").map(place) ?? here(call))
        let focus = arguments.flag("--focus")
        let side: SplitNodeView.Axis? = arguments.flag("--down") ? .vertical : arguments.flag("--right") ? .horizontal : nil
        let base = arguments.next()
        try arguments.finish()
        if let base, base.hasPrefix("-") { throw CommandError("didn't understand '\(base)'; see `whir help`", status: .usage) }

        // Checked first, so a mistake doesn't leave a pane behind.
        let folder = target.panel.content.workingDirectory ?? call.request.directory
        let repository = try await Repository.find(in: folder)
        if let base, await repository.commit(base) == nil { throw CommandError("there is no branch or commit called \(base)") }
        guard let fresh = target.session.openProject(beside: target.panel, axis: side, changesSince: .some(base), focus: false), let project = fresh.project else {
            throw CommandError("could not open it beside \(target.panel.id)")
        }
        if focus { tabs.reveal(fresh, in: target.session) }
        try await poll(every: 0.05, timeout: 30, call) { project.isSettled ? () : nil }
        if let problem = project.problem { throw CommandError("\(fresh.id): \(problem)") }
        return Reply(text: fresh.id, json: ["pane": fresh.id, "project": repository.root])
    }

    private func new(_ arguments: inout Arguments, _ call: Call) throws -> Reply {
        let here = try stage(here(call))
        let directory = try directory(&arguments, call) ?? here.panel.content.workingDirectory
        let focus = arguments.flag("--focus")
        let command = arguments.command()

        var workspace = tabs.place(of: here.session)?.workspace ?? tabs.activeWorkspace
        let existing = try arguments.option("--workspace")
        let named = try arguments.option("--new-workspace")
        try arguments.finish()
        if let existing {
            guard let index = tabs.workspaces.firstIndex(where: { $0.id == existing || $0.name == existing }) else {
                throw CommandError("there is no workspace \(existing); see `whir list`")
            }
            workspace = index
        } else if let named {
            workspace = tabs.appendWorkspace(named: named)
        }

        let terminal = TerminalView(directory: directory)
        let session = tabs.addSession(terminal, to: workspace, show: focus)
        if let command { terminal.run(command) }
        let id = session.allPanels()[0].id
        return Reply(text: id, json: ["pane": id, "session": session.id, "workspace": tabs.workspaces[workspace].id])
    }

    /// What the menus do, for the window in front.
    private func window(_ name: String, _ arguments: inout Arguments) throws -> Reply {
        let action = arguments.next()
        try arguments.finish()
        switch (name, action) {
        case ("tab", nil), ("tab", "new"): tabs.addSession()
        case ("tab", "close"): tabs.closeCurrentSession()
        case ("tab", "next"): tabs.selectNext()
        case ("workspace", "new"): tabs.addWorkspace()
        case ("sidebar", nil): tabs.toggleSidebar()
        case ("settings", nil): SettingsWindow.shared.show()
        default: throw CommandError("didn't understand '\(action ?? name)'; see `whir help`", status: .usage)
        }
        return Reply()
    }

    // MARK: - Typing

    private func send(_ arguments: inout Arguments, _ call: Call) async throws -> Reply {
        guard let id = arguments.nextPane() else {
            throw CommandError("say which pane: whir send p2 \"text\"", status: .usage)
        }
        let terminal = try terminal(id)
        let enter = arguments.flag("--enter")
        guard let text = try arguments.text().map(call.resolve), !text.isEmpty else {
            throw CommandError("say what to send", status: .usage)
        }
        try await ready(terminal, call)
        terminal.send(text: text)
        if enter {
            // Programs that judge pasting by speed would take a Return that
            // arrives with the text as part of it.
            try await Task.sleep(nanoseconds: 120_000_000)
            terminal.press(.enter)
        }
        return Reply()
    }

    private func key(_ arguments: inout Arguments, _ call: Call) async throws -> Reply {
        guard let id = arguments.nextPane() else {
            throw CommandError("say which pane: whir key p2 ctrl-c", status: .usage)
        }
        let terminal = try terminal(id)
        var keys: [KeyName] = []
        while let name = arguments.next() {
            guard let key = KeyName(name) else {
                throw CommandError("no key called '\(name)'; try enter, up, ctrl-c or shift-tab", status: .usage)
            }
            keys.append(key)
        }
        try arguments.finish()
        guard !keys.isEmpty else { throw CommandError("say which key", status: .usage) }
        try await ready(terminal, call)
        for key in keys {
            terminal.press(key)
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        return Reply()
    }

    private func ready(_ terminal: TerminalView, _ call: Call) async throws {
        try await poll(every: 0.05, timeout: 8, call) { terminal.isReady && terminal.pending.isEmpty ? () : nil }
    }

    // MARK: - Reading

    private func read(_ arguments: inout Arguments, _ call: Call) throws -> Reply {
        guard let id = arguments.nextPane() else { throw CommandError("say which pane: whir read p2", status: .usage) }
        let panel = try place(id).panel
        let lines = try arguments.number("--lines").map { max(1, Int(min($0, 1e9))) }
        let all = arguments.flag("--all")
        try arguments.finish()
        if let reader = panel.reader { throw CommandError("\(id) is a document; read the file itself: \(reader.file.path)") }
        if panel.welcome != nil { throw CommandError("\(id) is Whir's welcome page; there is nothing to read") }
        if panel.project != nil { throw CommandError("\(id) is a project; use git itself to see what it shows") }
        guard let terminal = panel.terminal else {
            throw CommandError("\(id) is a browser; use `whir browser snapshot \(id)` or `whir browser text \(id)`")
        }
        let rows = terminal.ghostty?.rows ?? 24
        var text = terminal.text(lines: all ? nil : lines.map { $0 + rows } ?? rows)
        if let lines, !all {
            // The last ones with something on them: below the prompt, most of
            // the screen can be empty.
            while text.last?.isWhitespace == true { text.removeLast() }
            text = text.split(separator: "\n", omittingEmptySubsequences: false).suffix(lines).joined(separator: "\n")
        }
        // A full-screen program draws over itself, so there is nothing further
        // back. Without being told, an agent takes the screen for all of it.
        let wantsMore = all || (lines ?? 0) > terminal.ghostty?.rows ?? 24
        let note = wantsMore && terminal.ghostty?.isFullScreen == true
            ? "\(id) is running a full-screen program, which keeps no history. This is only what is on its screen." : nil
        return Reply(text: text, json: ["pane": id, "text": text], note: note)
    }

    private func wait(_ arguments: inout Arguments, _ call: Call) async throws -> Reply {
        guard let id = arguments.nextPane() else { throw CommandError("say which pane: whir wait p2", status: .usage) }
        let timeout = try arguments.number("--timeout") ?? 600
        let text = try arguments.option("--text")
        let quiet = try arguments.number("--quiet")
        let exit = arguments.flag("--exit")
        try arguments.finish()
        guard [text != nil, quiet != nil, exit].filter({ $0 }).count <= 1 else {
            throw CommandError("wait for one thing at a time: --text, --quiet or --exit", status: .usage)
        }
        let panel = try place(id).panel
        guard panel.reader == nil && panel.project == nil && panel.welcome == nil || exit else {
            throw CommandError("\(id) is a \(panel.kind); there is nothing to wait for")
        }
        guard panel.browser == nil || exit else {
            throw CommandError("\(id) is a browser; use `whir browser wait \(id)`")
        }

        var since: Date?
        return try await poll(timeout: timeout, call) { () -> Reply? in
            guard let panel = self.tabs.find(pane: id)?.panel, let terminal = panel.terminal ?? nil else {
                if panel.terminal == nil, self.tabs.find(pane: id) != nil { return nil }
                if exit { return Reply(text: "closed", json: ["pane": id, "state": "closed"]) }
                throw CommandError("\(id) was closed")
            }
            if exit { return nil }

            let met: Bool
            if let text {
                met = terminal.text(lines: 2000).contains(text)
            } else if let quiet {
                met = terminal.isReady && Date().timeIntervalSince(terminal.lastOutput) >= quiet
            } else {
                // What was just sent may not have started anything yet, so it
                // has to stay settled for a moment.
                guard terminal.isSettled == true else { since = nil; return nil }
                let start = since ?? Date()
                since = start
                met = Date().timeIntervalSince(start) >= 0.8
            }
            guard met else { return nil }
            var (state, message) = self.state(of: panel)
            var json: [String: Any] = ["pane": id, "state": state]
            // An agent speaks for itself. For anything else the shell knows.
            if terminal.activity == nil, terminal.isSettled == true, let code = terminal.exitCode {
                state = code == 0 ? "finished" : "failed"
                message = "exit code \(code)"
                json["state"] = state
                json["exitCode"] = Int(code)
            }
            if !message.isEmpty { json["message"] = message }
            return Reply(text: message.isEmpty ? state : "\(state): \(message)", json: json)
        }
    }

    private func screenshot(_ arguments: inout Arguments, _ call: Call) async throws -> Reply {
        let place = try arguments.nextPane().map(place) ?? here(call)
        let file = arguments.next()
        try arguments.finish()
        let image: NSImage?
        if let browser = place.panel.browser { image = try await browser.picture() }
        else if let page = place.panel.reader?.page ?? place.panel.project?.page { image = try await page.picture() }
        else { image = place.panel.terminal?.snapshotImage() }
        let url = file.map(call.url) ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("whir-\(place.panel.id)-\(Int(Date().timeIntervalSince1970)).png")
        guard let tiff = image?.tiffRepresentation, let data = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw CommandError("could not take a picture of \(place.panel.id)")
        }
        do { try data.write(to: url) } catch { throw CommandError("could not write \(url.path): \(error.localizedDescription)") }
        return Reply(text: url.path, json: ["pane": place.panel.id, "file": url.path])
    }

    // MARK: - Arranging

    private func focus(_ arguments: inout Arguments) throws -> Reply {
        if let id = arguments.nextPane() {
            try arguments.finish()
            let place = try place(id)
            tabs.reveal(place.panel, in: place.session)
            return Reply()
        }
        let word = try arguments.next("pane, or left, right, up, down or waiting")
        try arguments.finish()
        switch word {
        case "left": tabs.current?.focus(direction: .left)
        case "right": tabs.current?.focus(direction: .right)
        case "up": tabs.current?.focus(direction: .up)
        case "down": tabs.current?.focus(direction: .down)
        case "waiting":
            guard let panel = tabs.revealWaiting() else { throw CommandError("no agent is waiting") }
            return Reply(text: panel.id, json: ["pane": panel.id])
        default: throw CommandError("there is no pane '\(word)'; see `whir list`", status: .usage)
        }
        return Reply()
    }

    private func resize(_ arguments: inout Arguments, _ call: Call) throws -> Reply {
        let place = try arguments.nextPane().map(place) ?? here(call)
        let word = try arguments.next("share of its split, such as 30%")
        try arguments.finish()
        guard let share = Double(word.hasSuffix("%") ? String(word.dropLast()) : word), (8...92).contains(share) else {
            throw CommandError("give a share of its split between 8% and 92%", status: .usage)
        }
        guard place.session.resize(place.panel, to: share / 100) else {
            throw CommandError("\(place.panel.id) is alone, so there is nothing to share with")
        }
        return Reply()
    }

    private func close(_ arguments: inout Arguments, _ call: Call) throws -> Reply {
        let place = try arguments.nextPane().map(place) ?? here(call)
        if let word = arguments.next(), word != "panel" { throw CommandError("there is no pane '\(word)'; see `whir list`", status: .usage) }
        try arguments.finish()
        // By hand this closes the window. As a side effect of tidying up, that
        // would take every other agent's work with it.
        if let task = tabs.task(of: place.panel) {
            tabs.end(task)
            return Reply()
        }
        guard tabs.workspaces.flatMap(\.sessions).flatMap({ $0.allPanels() }).count > 1 else {
            throw CommandError("\(place.panel.id) is the last pane, and closing it would quit Whir")
        }
        place.session.close(place.panel)
        return Reply()
    }
}
