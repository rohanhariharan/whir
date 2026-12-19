import Foundation

/// `whir events`: what happens in the panes, a line at a time, for as long as
/// somebody listens.
extension CommandRunner {
    private struct Seen: Equatable {
        var state: String
        var message: String
        var program: String?
        var ended: Date?
        var isFocused: Bool
    }

    func events(_ arguments: inout Arguments, _ call: Call) async throws -> Reply {
        let timeout = try arguments.number("--timeout")
        var only: [String] = []
        while let id = arguments.nextPane() { only.append(id) }
        try arguments.finish()
        for id in only { _ = try place(id) }
        call.client.allowPauses()

        func tell(_ event: String, _ pane: String, _ words: String = "", _ more: [String: Any] = [:]) {
            let now = (Date().timeIntervalSince1970 * 1000).rounded() / 1000
            let json = more.merging(["event": event, "pane": pane, "time": now]) { $1 }
            let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])
            let line = [pane, event, words].filter { !$0.isEmpty }.joined(separator: "  ")
            call.client.answer(ControlResponse(text: line + "\n", json: data.map { String(decoding: $0, as: UTF8.self) }, more: true))
        }

        func look() -> [(panel: PanelView, seen: Seen)] {
            let current = tabs.current
            return (tabs.workspaces.flatMap(\.sessions) + tabs.tasks.compactMap(\.shelf)).flatMap { session in
                session.allPanels().filter { only.isEmpty || only.contains($0.id) }.map { panel in
                    let (state, message) = self.state(of: panel)
                    return (panel, Seen(
                        state: state, message: message, program: panel.terminal?.session.foregroundProgram(),
                        ended: panel.terminal?.commandEnded, isFocused: session === current && panel === session.focused
                    ))
                }
            }
        }

        // What is there already is not news; `whir list` has it.
        var before = Dictionary(look().map { ($0.panel.id, $0.seen) }) { first, _ in first }
        do {
            return try await poll(timeout: timeout ?? 1e10, call) { () -> Reply? in
                // Somebody who reads slowly gets fewer, not a growing pile.
                guard !call.client.isBehind else { return nil }
                let now = look()
                for id in Set(before.keys).subtracting(now.map(\.panel.id)).sorted() {
                    before[id] = nil
                    tell("closed", id)
                }
                for (panel, seen) in now {
                    let id = panel.id, was = before[id]
                    before[id] = seen
                    if was == nil {
                        let folder = panel.content.workingDirectory ?? ""
                        tell("opened", id, [panel.kind, folder].filter { !$0.isEmpty }.joined(separator: "  "), [
                            "kind": panel.kind, "title": panel.content.title, "directory": folder,
                        ])
                    }
                    if let ended = seen.ended, ended != was?.ended, was != nil {
                        let code = panel.terminal?.exitCode
                        tell("command", id, code.map { "exit code \($0)" } ?? "", code.map { ["exitCode": Int($0)] } ?? [:])
                    }
                    if was == nil ? seen.program != nil : seen.program != was?.program {
                        tell("program", id, seen.program ?? "", seen.program.map { ["program": $0] } ?? [:])
                    }
                    if seen.state != was?.state || seen.message != was?.message {
                        tell("state", id, seen.message.isEmpty ? seen.state : "\(seen.state): \(seen.message)",
                             ["state": seen.state].merging(seen.message.isEmpty ? [:] : ["message": seen.message]) { $1 })
                    }
                    if seen.isFocused, was?.isFocused != true { tell("focused", id) }
                }
                if !only.isEmpty, before.isEmpty { return Reply() }
                return nil
            }
        } catch let error as CommandError where error.status == .timeout {
            // Being asked to stop then is not a failure.
            return Reply()
        }
    }
}
