import AppKit

/// Looks for words in every terminal at once, newest first in each. The text is
/// read when the search opens, a pane at a time so that nothing stops for it,
/// and searched on a thread of its own.
final class PaneSearch {
    struct Match {
        var pane: String
        var line: String
        /// How many newer matches the pane has, to find this one again.
        var newer: Int
    }

    private let queue = DispatchQueue(label: "dev.ptype.whir.search", qos: .userInitiated)
    private var waiting: [(pane: String, terminal: TerminalView)]
    private var texts: [(pane: String, text: NSString)] = []
    private var words = ""
    private var isFresh = true
    private var turn = 0
    /// Called again as more panes have been read.
    var onMatches: (([Match], _ isDone: Bool) -> Void)?

    private static let perPane = 50, longest = 400

    init(_ terminals: [(pane: String, terminal: TerminalView)]) {
        waiting = terminals
        readNext()
    }

    private func readNext() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.waiting.isEmpty else { return }
            let (pane, terminal) = self.waiting.removeFirst()
            self.texts.append((pane, terminal.text(lines: nil) as NSString))
            self.look()
            self.readNext()
        }
    }

    func look(for words: String) {
        self.words = words
        look()
    }

    private func look() {
        turn += 1
        let words = words, texts = texts, isDone = waiting.isEmpty, mine = turn
        guard !words.isEmpty else { onMatches?([], true); return }
        queue.async { [weak self] in
            var found: [Match] = []
            for (pane, text) in texts {
                // Something newer was typed, so nobody wants the rest.
                guard let self, DispatchQueue.main.sync(execute: { self.turn == mine }) else { return }
                found += Self.matches(of: words, in: text, pane: pane)
            }
            DispatchQueue.main.async {
                guard let self, self.turn == mine else { return }
                self.onMatches?(found, isDone)
            }
        }
    }

    private static func matches(of words: String, in text: NSString, pane: String) -> [Match] {
        var found: [Match] = [], end = text.length, newer = 0, lastLine = -1
        while found.count < perPane, end > 0 {
            let range = text.range(of: words, options: [.caseInsensitive, .backwards, .literal], range: NSRange(location: 0, length: end))
            guard range.location != NSNotFound else { break }
            let line = text.lineRange(for: range)
            if line.location != lastLine {
                lastLine = line.location
                // From a little before the match, when the line is long.
                var from = line.location
                if range.location - line.location > 60 {
                    from = range.location - 30
                    let space = text.range(of: " ", range: NSRange(location: from, length: 30))
                    if space.location != NSNotFound { from = NSMaxRange(space) }
                }
                let shown = text.substring(with: text.rangeOfComposedCharacterSequences(for: NSRange(location: from, length: min(longest, NSMaxRange(line) - from))))
                found.append(Match(pane: pane, line: (from > line.location ? "…" : "") + shown.trimmingCharacters(in: .whitespacesAndNewlines), newer: newer))
            }
            newer += 1
            end = range.location
        }
        return found
    }
}

extension TabHost {
    /// Every terminal, the one in front first, then in the order of the sidebar.
    private var searchable: [(session: Session, panel: PanelView, place: String)] {
        let groups = workspaces.flatMap { workspace in workspace.sessions.map { ($0, workspace.name) } }
            + tasks.compactMap { $0.shelf.map { ($0, "Background") } } + (dropped.map { [($0, "Drop-down")] } ?? [])
        let all = groups.flatMap { session, name in session.allPanels().filter { $0.terminal != nil }.map { (session: session, panel: $0, place: name) } }
        let here = front?.focused
        return all.filter { $0.panel === here } + all.filter { $0.panel !== here }
    }

    /// Search all of them from one box. Choosing a line goes to it, with the
    /// pane's own find bar open on the same words.
    func toggleSearch() {
        let panes = searchable
        let search = PaneSearch(panes.map { ($0.panel.id, $0.panel.terminal!) })
        present(CommandPalette(placeholder: "Find in every terminal") { [weak self] words, show in
            search.onMatches = { matches, isDone in
                let items = matches.compactMap { match -> PaletteItem? in
                    guard let pane = panes.first(where: { $0.panel.id == match.pane }) else { return nil }
                    let title = pane.panel.heading.title
                    return PaletteItem(
                        title: match.line, detail: title == pane.place ? title : "\(title) · \(pane.place)",
                        program: pane.panel.heading.program ?? "zsh"
                    ) { [weak self, weak session = pane.session, weak panel = pane.panel] in
                        guard let self, let session, let panel else { return }
                        self.reveal(panel, in: session)
                        panel.showFind(words, newer: match.newer)
                    }
                }
                show(items.isEmpty && isDone && !words.isEmpty ? nil : items)
            }
            search.look(for: words)
        }, as: .search)
    }
}
