import AppKit

/// What you wrote beside a line of a diff.
struct ReviewComment {
    var path: String
    var line: Int
    /// The line was taken out, so its number is the old one.
    var isRemoved: Bool
    var text: String
    var words: String
    /// A commit or pull request, when it isn't about the files as they are.
    var place: String

    init?(_ note: [String: Any]) {
        guard let path = note["path"] as? String, let words = note["words"] as? String, !words.isEmpty else { return nil }
        self.path = path
        self.words = words
        line = note["number"] as? Int ?? 0
        isRemoved = note["kind"] as? String == "del"
        text = note["text"] as? String ?? ""
        place = note["place"] as? String ?? ""
    }

    /// All of them as one message for an agent.
    static func message(_ comments: [ReviewComment]) -> String {
        let parts = comments.enumerated().map { index, comment in
            let place = comment.place.isEmpty ? "" : " in \(comment.place)"
            let words = comment.words.components(separatedBy: .newlines).joined(separator: "\n   ")
            return "\(index + 1). \(comment.path), \(comment.isRemoved ? "removed line" : "line") \(comment.line)\(place)\n"
                + "   > \(comment.text.trimmingCharacters(in: .whitespaces).prefix(300))\n   \(words)"
        }
        let text = "Please address \(comments.count == 1 ? "this review comment" : "these review comments") on the changes:\n\n" + parts.joined(separator: "\n\n")
        // A file can hold anything, and this is about to be typed for you.
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 == "\n" || $0.properties.generalCategory != .control && $0.properties.generalCategory != .format }))
    }
}

extension TabHost {
    /// Agents working in the same project, those in the same session first.
    func reviewers(for project: ProjectView, in session: Session) -> [ProjectView.Reviewer] {
        let found = agents.compactMap { agent -> (agent: AgentInfo, isNear: Bool, title: String?)? in
            guard let place = find(pane: agent.id), let terminal = place.panel.terminal,
                  let folder = terminal.session.workingDirectory(), project.contains(folder) else { return nil }
            return (agent, place.session === session, terminal.programTitle)
        }
        return (found.filter(\.isNear) + found.filter { !$0.isNear }).map { one in
            let isOnly = found.filter { $0.agent.name == one.agent.name }.count == 1
            return .init(pane: one.agent.id, name: isOnly ? one.agent.name : "\(one.agent.name), \(one.title ?? one.agent.id)")
        }
    }

    /// Nil if it went, or why it didn't.
    func send(_ text: String, toAgentIn pane: String) -> String? {
        guard let agent = agents.first(where: { $0.id == pane }), let place = find(pane: pane), let terminal = place.panel.terminal,
              // Looked at now: in a shell, each line would be a command.
              terminal.session.foregroundProgram() == agent.program else { return "That agent isn’t running any more." }
        guard agent.state != .blocked else { return "\(agent.name) is waiting for an answer. Answer it first, then send your comments." }
        terminal.send(text: text)
        // Return on its own, so it isn't taken for part of the text.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak terminal] in
            guard let terminal, terminal.session.foregroundProgram() == agent.program else { return }
            terminal.press(.enter)
        }
        reveal(place.panel, in: place.session)
        return nil
    }
}
