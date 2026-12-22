import AppKit

/// Answers commands. The panes and the browser each have a file of their own;
/// this finds the right one and deals with what they have in common.
@MainActor
final class CommandRunner {
    let tabs: TabHost
    /// Dev hooks that need the window.
    var develop: ((_ words: [String], _ request: ControlRequest) async throws -> String?)?

    init(tabs: TabHost) { self.tabs = tabs }

    struct Reply {
        var text = ""
        var json: Any?
        /// Something the caller should know that isn't the answer itself.
        var note: String?
    }

    func answer(_ request: ControlRequest, _ client: ControlClient) {
        Task { @MainActor in
            do {
                guard Preferences.allowsControl else {
                    throw CommandError("commands are turned off in Jet's settings, under Agents")
                }
                let reply = try await run(request, client)
                var response = ControlResponse(text: reply.text, note: reply.note)
                if let json = reply.json,
                   let data = try? JSONSerialization.data(
                       withJSONObject: json, options: [.fragmentsAllowed, .prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                   ) {
                    response.json = String(decoding: data, as: UTF8.self)
                }
                client.answer(response)
            } catch let error as CommandError {
                var response = ControlResponse(status: error.status.rawValue, error: error.report)
                response.json = (try? JSONSerialization.data(withJSONObject: error.parts, options: [.sortedKeys, .withoutEscapingSlashes]))
                    .map { String(decoding: $0, as: UTF8.self) }
                client.answer(response)
            } catch {
                client.answer(ControlResponse(status: 1, error: error.localizedDescription))
            }
        }
    }

    private func run(_ request: ControlRequest, _ client: ControlClient) async throws -> Reply {
        var arguments = Arguments(request.arguments)
        let name = arguments.next() ?? ""
        let call = Call(request: request, client: client)
        if name == "browser" { return try await browser(&arguments, call) }
        if name == "gbox" { return try await gbox(&arguments, call) }
        if name == "worktree" { return try await worktree(&arguments, call) }
        if let reply = try await pane(name, &arguments, call) { return reply }
        if let text = try await develop?(request.arguments, request) { return Reply(text: text) }
        throw CommandError("no command called '\(name)'; see `jet help`", status: .usage)
    }

    /// The parts of `jet gbox` that need the app: it runs the ones in panes.
    private func gbox(_ arguments: inout Arguments, _ call: Call) async throws -> Reply {
        let action = arguments.next()
        if let action, ["do", "snapshot", "setup"].contains(action) { return try await gboxAgent(action, &arguments) }
        let force = arguments.flag("--force")
        guard let name = arguments.next(), Boxes.isName(name) else { throw CommandError("which gbox?", status: .usage) }
        try arguments.finish()
        switch action {
        case "open":
            return Reply(text: try tabs.openScreen(name, beside: try stage(here(call))))
        case "stop":
            guard let box = GBox.running[name] else { throw CommandError("\(name) isn't running in this Jet") }
            if force { box.turnOff() } else { box.shutDown() }
            return Reply(text: "")
        default:
            throw CommandError("see jet gbox help", status: .usage)
        }
    }

    /// Seeing and using the desktop inside a gbox.
    private func gboxAgent(_ action: String, _ arguments: inout Arguments) async throws -> Reply {
        let interactive = arguments.flag("--interactive")
        let wantsSnapshot = arguments.flag("--snapshot")
        guard let name = arguments.next(), Boxes.isName(name) else { throw CommandError("which gbox?", status: .usage) }
        guard let box = GBox.running[name] else { throw CommandError("\(name) isn't running in this Jet") }
        let steps = action == "do" ? arguments.steps() : []
        if action != "do" { try arguments.finish() }
        if action == "setup" {
            return Reply(text: "In \(name), open Terminal and run this once:\n\n\(GBoxAgent.setup)")
        }
        if action == "do", steps.isEmpty { throw CommandError("say what to do: open Text Editor , type hello , press enter", status: .usage) }

        // As long as its waits could take, and a while more.
        let waits = steps.filter { $0.first == "wait" }.reduce(0.0) { total, step in
            total + (step.firstIndex(of: "--timeout").flatMap { step.indices.contains($0 + 1) ? Double(step[$0 + 1]) : nil } ?? 30)
        }
        let request: [String: Any] = [
            "steps": steps, "snapshot": action == "snapshot" || wantsSnapshot, "interactive": interactive,
        ]
        let answer = try await box.ask(try JSONSerialization.data(withJSONObject: request), timeout: min(waits, 3600) + 30)
        guard let said = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any] else {
            throw CommandError("\(name)'s agent said something unreadable")
        }
        if let error = said["error"] as? String { throw CommandError(error) }
        let text = said["text"] as? String ?? ""
        return Reply(text: text, json: ["text": text])
    }

    struct Call {
        var request: ControlRequest
        var client: ControlClient

        func url(forPath path: String) -> URL {
            URL(
                fileURLWithPath: (path as NSString).expandingTildeInPath,
                relativeTo: URL(fileURLWithPath: request.directory, isDirectory: true)
            ).absoluteURL.standardizedFileURL
        }

        /// `-` means what was piped in.
        func resolve(_ text: String) -> String { text == "-" ? request.input ?? "" : text }
    }

    // MARK: - Finding panes

    typealias Place = (session: Session, panel: PanelView)

    func place(_ id: String) throws -> Place {
        guard let found = tabs.find(pane: id) else { throw CommandError("there is no pane \(id); see `jet list`") }
        return found
    }

    /// The pane the command was typed in, or the one in front for a command that
    /// came from somewhere else.
    func here(_ call: Call) throws -> Place {
        if let id = call.request.pane, let found = tabs.find(pane: id) { return found }
        guard let session = tabs.current, let panel = session.focused else { throw CommandError("no pane is open; `jet new` opens one") }
        return (session, panel)
    }

    /// Where something new can be seen. A task in the background is nowhere, so
    /// for one it is whatever is on screen.
    func stage(_ place: Place) throws -> Place {
        guard tabs.place(of: place.session) == nil, place.session !== tabs.dropped else { return place }
        guard let session = tabs.current, let panel = session.focused else { throw CommandError("no pane is open; `jet new` opens one") }
        return (session, panel)
    }

    func terminal(_ id: String) throws -> TerminalView {
        guard let terminal = try place(id).panel.terminal else {
            let kind = try place(id).panel.kind
            throw kind == "browser" ? CommandError("\(id) is a browser; use `jet browser` with it")
                : CommandError("\(id) is a \(kind), which can't be typed in")
        }
        return terminal
    }

    /// Check something over and over until it has an answer.
    func poll<T>(every interval: TimeInterval = 0.1, timeout: TimeInterval, _ call: Call, _ check: () async throws -> T?) async throws -> T {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let result = try await check() { return result }
            if call.client.hasLeft { throw CommandError("interrupted") }
            if Date() > deadline { throw CommandError("nothing after \(Int(timeout)) s", status: .timeout) }
            try await Task.sleep(nanoseconds: UInt64(interval * 1e9))
        }
    }
}
