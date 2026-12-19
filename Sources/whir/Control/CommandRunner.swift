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
                    throw CommandError("commands are turned off in Whir's settings, under Agents")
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
                client.answer(ControlResponse(status: error.status.rawValue, error: error.message))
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
        if name == "worktree" { return try await worktree(&arguments, call) }
        if let reply = try await pane(name, &arguments, call) { return reply }
        if let text = try await develop?(request.arguments, request) { return Reply(text: text) }
        throw CommandError("no command called '\(name)'; see `whir help`", status: .usage)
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
        guard let found = tabs.find(pane: id) else { throw CommandError("there is no pane \(id); see `whir list`") }
        return found
    }

    /// The pane the command was typed in, or the one in front for a command that
    /// came from somewhere else.
    func here(_ call: Call) throws -> Place {
        if let id = call.request.pane, let found = tabs.find(pane: id) { return found }
        guard let session = tabs.current, let panel = session.focused else { throw CommandError("no pane is open; `whir new` opens one") }
        return (session, panel)
    }

    /// Where something new can be seen. A task in the background is nowhere, so
    /// for one it is whatever is on screen.
    func stage(_ place: Place) throws -> Place {
        guard tabs.place(of: place.session) == nil, place.session !== tabs.dropped else { return place }
        guard let session = tabs.current, let panel = session.focused else { throw CommandError("no pane is open; `whir new` opens one") }
        return (session, panel)
    }

    func terminal(_ id: String) throws -> TerminalView {
        guard let terminal = try place(id).panel.terminal else {
            let kind = try place(id).panel.kind
            throw kind == "browser" ? CommandError("\(id) is a browser; use `whir browser` with it")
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
