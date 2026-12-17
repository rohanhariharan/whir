import AppKit

/// A command running out of sight. It is an ordinary terminal in a session that
/// isn't in any workspace, so everything that works on a pane works on it, and
/// it carries on whatever happens to the pane it was started from.
final class BackgroundTask {
    enum State: Equatable {
        case running, done
        /// An agent wants an answer.
        case waiting(String)
        case failed(Int32?)
    }

    let panel: PanelView
    let command: String
    let name: String?
    var started: Date
    var ended: Date?
    /// The hidden session it sits in. Nil while it is open among the others.
    var shelf: Session?
    /// When it last changed between busy and idle, if it isn't clear yet that
    /// it means it.
    private var since: Date?

    var terminal: TerminalView { panel.terminal! }
    var title: String { name ?? command }

    init(panel: PanelView, command: String, name: String?, started: Date = Date(), ended: Date? = nil) {
        self.panel = panel
        self.command = command
        self.name = name
        self.started = started
        self.ended = ended
    }

    var state: State {
        if let activity = terminal.activity, activity.state == .blocked { return .waiting(activity.message) }
        guard ended != nil else { return .running }
        if let code = terminal.exitCode { return code == 0 ? .done : .failed(code) }
        return terminal.session.isOver ? .failed(nil) : .done
    }

    /// How long it has run, or ran.
    var time: String {
        let seconds = max(0, Int((ended ?? Date()).timeIntervalSince(started)))
        switch seconds {
        case ..<60: return "\(seconds)s"
        case ..<3600: return "\(seconds / 60)m"
        case ..<86400: return "\(seconds / 3600)h \(seconds / 60 % 60)m"
        default: return "\(seconds / 86400)d \(seconds / 3600 % 24)h"
        }
    }

    /// Notice whether it has finished, or been started again by hand.
    func update() {
        let now = Date()
        if terminal.session.isOver {
            ended = ended ?? now
            return
        }
        let busy = !terminal.isReady || !terminal.pending.isEmpty || terminal.session.foregroundProgram() != nil
        guard busy == (ended != nil) else { return since = nil }
        let start = since ?? now
        since = start
        if busy {
            // A prompt runs programs of its own, but not for long.
            guard now.timeIntervalSince(start) > 0.9 else { return }
            terminal.exitCode = nil
            (started, ended) = (start, nil)
        } else if terminal.exitCode != nil {
            ended = terminal.commandEnded ?? now
        } else {
            // A shell that says nothing can only be watched. zsh does say, so
            // its silence is more likely a loop between two commands.
            guard now.timeIntervalSince(start) > (terminal.session.shellName == "zsh" ? 10 : 1.5) else { return }
            ended = start
        }
        since = nil
    }
}

extension TabHost {
    /// More finished ones than this, and the oldest make way.
    private static let finishedLimit = 10

    func task(of panel: PanelView) -> BackgroundTask? { tasks.first { $0.panel === panel } }

    /// Run a line of shell out of sight.
    func runInBackground(_ line: String, command: String, name: String?, directory: String?) -> BackgroundTask {
        let terminal = TerminalView(directory: directory)
        let task = BackgroundTask(panel: PanelView(terminal), command: command, name: name)
        tasks.append(task)
        shelve(task)
        terminal.run(line)
        refresh()
        return task
    }

    func shelve(_ task: BackgroundTask) {
        task.panel.split = nil
        let session = Session(frame: content.bounds, panel: task.panel)
        adopt(session)
        session.onEmpty = { [weak self, weak task] in if let task { self?.end(task) } }
        task.shelf = session
        session.layoutSubtreeIfNeeded()
    }

    /// Closing the panel of a task that is still going only puts it away.
    func putAway(_ panel: PanelView) -> Bool {
        guard let task = task(of: panel) else { return false }
        guard task.ended == nil, !task.terminal.session.isOver else {
            tasks.removeAll { $0 === task }
            return false
        }
        shelve(task)
        refresh()
        return true
    }

    /// Bring a task on screen, beside what is there.
    func open(_ task: BackgroundTask) {
        guard let shelf = task.shelf else {
            if let place = find(pane: task.panel.id) { reveal(place.panel, in: place.session) }
            return
        }
        guard let session = current, let target = session.focused else { return }
        task.shelf = nil
        task.panel.removeFromSuperview()
        shelf.removeFromSuperview()
        let room = session.room(beside: target)
        session.split(room.panel, axis: room.axis, placing: task.panel)
    }

    /// Stop it if it is running, and forget it.
    func end(_ task: BackgroundTask) {
        tasks.removeAll { $0 === task }
        if let shelf = task.shelf {
            task.shelf = nil
            shelf.tearDown()
            shelf.removeFromSuperview()
        } else if let place = find(pane: task.panel.id) {
            // Its being the last thing open is no reason to quit.
            if workspaces.flatMap(\.sessions).count == 1, place.session.allPanels().count == 1 { addSession() }
            place.session.close(place.panel)
        }
        refresh()
    }

    func updateTasks() {
        tasks.forEach { $0.update() }
        let finished = tasks.filter { $0.ended != nil && $0.shelf != nil }.sorted { $0.ended! < $1.ended! }
        finished.dropLast(Self.finishedLimit).forEach(end)
    }
}
