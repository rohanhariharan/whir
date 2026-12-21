import AppKit

/// Where everything was, written down as it changes, so that shells which are
/// still running go back where you left them. It is only a map: a shell that is
/// running but not on it gets a place anyway. One that ended is left out, and
/// one that was cut off, by a restart, comes back new, with its agent.
struct Layout: Codable, Equatable {
    struct Pane: Codable, Equatable {
        enum Kind: String, Codable { case terminal, browser, document, project }
        var kind: Kind
        /// Shells remember this, as `WHIR_PANE`.
        var id: String
        var shell: String?
        /// The shell it runs, by path, if not the one in Settings.
        var shellPath: String?
        var folder: String?
        /// The computer it is on, if not this one.
        var host: String?
        /// What finds its shell there again, in tmux.
        var far: String?
        var address: String?
        var base: String?
        var editor: String?
        var editing: String?
        /// The agent in front, and its conversation.
        var agent: Conversation?
        /// How its program asked to be started again.
        var resume: Resume?
        /// What to run, in a layout that was saved by name.
        var command: String?
    }

    /// A pane, or a split and its two halves.
    struct Node: Codable, Equatable {
        var pane: Pane?
        var stacked: Bool?
        var ratio: Double?
        var halves: [Node]?
    }

    struct Group: Codable, Equatable {
        var root: Node
        var focused: String?
    }

    struct Place: Codable, Equatable {
        var name: String
        var color: Int
        var collapsed: Bool
        var selected: Int
        var sessions: [Group]
    }

    /// A command in the background. It has a node of its own unless it is open
    /// among the workspaces.
    struct Task: Codable, Equatable {
        var pane: String
        var node: Node?
        var command: String
        var name: String?
        var started: Double
        var ended: Double?
        var log: String?
        var starter: String?
        var isReported: Bool?
        var notifies: Bool?
    }

    var workspaces: [Place]
    var active: Int
    var tasks: [Task]?
    var window: [Double]?

    // MARK: - On disk

    static func load() -> Layout? {
        (try? Data(contentsOf: Keeping.layout)).flatMap { try? JSONDecoder().decode(Layout.self, from: $0) }
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        // Addresses can hold secrets, so it is written where only you can read.
        let path = Keeping.layout.path, fresh = path + ".new"
        guard FileManager.default.createFile(atPath: fresh, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(fresh, path) != 0 { unlink(fresh) }
    }

    static func forget() { unlink(Keeping.layout.path) }

    // MARK: - Going back

    /// This, without the shells that have ended, and with those it missed.
    /// Those that were `cut` off come back as new shells, except a task's: a
    /// server is for whoever started it to start again.
    func keeping(_ running: [String], cut: [String] = []) -> Layout {
        var missing = Set(running), revivable = Set(cut)
        let tasked = Set((tasks ?? []).map(\.pane))
        var ids = Set<String>()
        func trim(_ node: Node) -> Node? {
            if var pane = node.pane {
                if pane.kind == .terminal {
                    // Two panes can't share a shell.
                    if let shell = pane.shell, missing.remove(shell) != nil {
                        pane.agent = nil
                        pane.resume = nil
                    } else {
                        // One whose connection was lost has none, and connects again.
                        guard pane.shell.map({ revivable.remove($0) != nil }) ?? (pane.host != nil), !tasked.contains(pane.id) else { return nil }
                        pane.shell = nil
                    }
                }
                guard ShortID.isOne(pane.id, "p"), ids.insert(pane.id).inserted else { return nil }
                return Node(pane: pane)
            }
            let halves = (node.halves ?? []).compactMap(trim)
            guard halves.count == 2 else { return halves.first }
            var node = node
            node.halves = halves
            return node
        }
        var kept = self
        kept.workspaces = workspaces.compactMap { place in
            var place = place
            let chosen = place.sessions[safe: place.selected]
            let trimmed = place.sessions.compactMap { group in trim(group.root).map { (was: group, is: Group(root: $0, focused: group.focused)) } }
            place.sessions = trimmed.map(\.is)
            place.selected = trimmed.firstIndex { $0.was == chosen } ?? 0
            return place.sessions.isEmpty ? nil : place
        }
        let here = workspaces[safe: active]?.name
        kept.active = kept.workspaces.firstIndex { $0.name == here } ?? 0

        kept.tasks = tasks?.compactMap { task in
            guard let node = task.node else { return ids.contains(task.pane) ? task : nil }
            var task = task
            task.node = trim(node)
            return task.node?.pane?.id == task.pane ? task : nil
        }

        let strays = running.filter(missing.contains)
        if !strays.isEmpty {
            if kept.workspaces.isEmpty {
                kept.workspaces = [Place(name: "whir", color: 0, collapsed: false, selected: 0, sessions: [])]
            }
            // Their own names for themselves are lost, so they get new ones.
            kept.workspaces[kept.active].sessions += strays.map { Group(root: Node(pane: Pane(kind: .terminal, id: "", shell: $0))) }
        }
        return kept
    }
}

extension Layout.Node {
    /// Read back from the views.
    init?(_ view: NSView) {
        if let panel = view as? PanelView {
            var pane = Layout.Pane(kind: .terminal, id: panel.id)
            if let terminal = panel.terminal {
                // Nothing to go back to: it never started.
                guard let shell = terminal.shell else { return nil }
                pane.host = terminal.host?.destination
                pane.shellPath = terminal.shellPath
                pane.far = terminal.host == nil ? nil : terminal.far
                pane.shell = terminal.isCutOff ? nil : shell
                pane.folder = terminal.workingDirectory
                pane.editor = terminal.editor?.program
                pane.editing = terminal.editor?.file
                pane.agent = terminal.conversation
                pane.resume = terminal.resume
            } else if let browser = panel.browser {
                pane.kind = .browser
                pane.address = browser.web.url?.absoluteString
                pane.folder = browser.workingDirectory
            } else if let reader = panel.reader {
                pane.kind = .document
                pane.address = reader.file.path
                pane.folder = reader.workingDirectory
            } else if let project = panel.project {
                pane.kind = .project
                pane.folder = project.folder
                pane.base = project.base
                pane.host = project.host?.destination
            } else {
                // The welcome is for starting out, not for coming back to.
                return nil
            }
            self.pane = pane
            return
        }
        guard let split = view as? SplitNodeView else { return nil }
        let halves = [Layout.Node(split.first), Layout.Node(split.second)].compactMap { $0 }
        guard halves.count == 2 else {
            guard let only = halves.first else { return nil }
            self = only
            return
        }
        stacked = split.axis == .vertical
        ratio = Double((split.restingRatio * 1000).rounded() / 1000)
        self.halves = halves
    }

    /// The views again. `agents` says whether a shell that has to start again
    /// reopens the conversation its agent had; `earlier` is what panes showed
    /// before, by name, to put back on their screens.
    func build(agents: Bool = Preferences.reopensAgents, earlier: [String: [UInt8]] = [:]) -> NSView {
        if let halves, halves.count == 2 {
            let first = halves[0].build(agents: agents, earlier: earlier), second = halves[1].build(agents: agents, earlier: earlier)
            let share = CGFloat(min(0.92, max(0.08, ratio ?? 0.5)))
            let split = SplitNodeView(axis: stacked == true ? .vertical : .horizontal, ratio: share, first: first, second: second)
            (first as? PanelView)?.split = split
            (second as? PanelView)?.split = split
            return split
        }
        let pane = pane!
        let content: PaneContent
        switch pane.kind {
        case .terminal:
            // A shell cut off by a restart starts again, and so does its agent,
            // in the folder it keeps its conversations by.
            let isThere = { FileManager.default.fileExists(atPath: $0) }
            let returns = pane.shell == nil && agents
            let resume = returns ? pane.resume.flatMap { isThere($0.folder) ? $0 : nil } : nil
            let reopening = resume.flatMap { resume in resume.command.map { (resume.folder, $0) } }
                ?? (returns ? pane.agent.flatMap { agent in agent.command.map { (agent.folder, $0) } } : nil)
            let folder = reopening.map(\.0).flatMap { isThere($0) ? $0 : nil }
            let terminal = TerminalView(
                directory: folder ?? pane.folder, resuming: pane.shell,
                // Never this Mac in its place, even if the name is spoilt.
                host: pane.host.map { RemoteHost(destination: $0) ?? RemoteHost(name: $0) }, far: pane.far,
                shellPath: pane.shellPath
            )
            if let editor = pane.editor, let file = pane.editing, pane.shell != nil { terminal.editor = (editor, file) }
            terminal.earlier = earlier[pane.id]
            if let command = reopening?.1, folder != nil { terminal.run(command) }
            // Anywhere else, it could do something it wasn't meant to.
            else if pane.shell == nil, let command = pane.command, isThere(pane.folder ?? NSHomeDirectory()) { terminal.run(command) }
            content = terminal
        case .browser: content = BrowserView(url: pane.address.flatMap(URL.init), directory: pane.folder)
        case .document: content = ReaderView(file: URL(fileURLWithPath: pane.address ?? "/"), directory: pane.folder)
        case .project: content = ProjectView(folder: pane.folder ?? NSHomeDirectory(), base: pane.base, host: pane.host.map { RemoteHost(destination: $0) ?? RemoteHost(name: $0) })
        }
        return PanelView(content, id: pane.id.isEmpty ? nil : pane.id)
    }

    /// The same panes, to start again: their shells are gone.
    var restarting: Layout.Node {
        var node = self
        node.pane?.shell = nil
        node.pane?.far = nil
        node.halves = halves?.map(\.restarting)
        return node
    }

    /// Every pane's name, so new ones are never given the same.
    var names: [String] { pane.map { [$0.id] } ?? (halves ?? []).flatMap(\.names) }
}
