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
    /// The file with everything it printed.
    var log: String?
    /// The pane whose `whir wait --any` hears how it ended, and whether it has.
    var starter: String?
    var isReported = false
    /// Tell the person when it ends.
    var notifies = false

    /// How it went, as commands put it.
    struct Ending {
        var text: String
        var json: [String: Any]
    }

    func ending(closed: Bool = false) -> Ending {
        var json: [String: Any] = ["pane": panel.id], text = "closed"
        json.merge(details) { $1 }
        if !closed {
            if case .failed = state { text = "failed" } else { text = "finished" }
        }
        json["state"] = text
        if !closed, let code = terminal.exitCode {
            (json["exitCode"], json["message"]) = (Int(code), "exit code \(code)")
            text += ": exit code \(code)"
        }
        return Ending(text: text, json: json)
    }

    /// What commands say about it besides how it is doing.
    var details: [String: Any] {
        var json: [String: Any] = ["command": command]
        if let name { json["name"] = name }
        if let log { json["logPath"] = log }
        return json
    }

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
        Elapsed.text((ended ?? Date()).timeIntervalSince(started))
    }

    /// Notice whether it has finished, or been started again by hand.
    func update() {
        let now = Date()
        if terminal.activity?.state == .working { isReported = false }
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
            isReported = false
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
    func runInBackground(_ line: String, command: String, name: String?, directory: String?, starter: String?, notifies: Bool) -> BackgroundTask {
        let terminal = TerminalView(directory: directory)
        let task = BackgroundTask(panel: PanelView(terminal), command: command, name: name)
        (task.starter, task.notifies) = (starter, notifies)
        removeOldLogs()
        task.log = TaskLog.newPath(for: task.panel.id)
        terminal.log = task.log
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
        session.onEmpty = { [weak self, weak task] _ in
            guard let self, let task else { return }
            // Its shell went, which nobody asked for.
            self.tell(of: task, closed: true)
            self.end(task)
        }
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
        task.shelf = nil
        task.panel.removeFromSuperview()
        shelf.removeFromSuperview()
        guard let session = current, let target = session.focused else {
            addSession(task.panel, to: activeWorkspace, show: true)
            return
        }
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
            place.session.close(place.panel)
        }
        refresh()
    }

    func updateTasks() {
        for task in tasks {
            let wasRunning = task.ended == nil
            task.update()
            if wasRunning, task.ended != nil { notify(of: task) }
        }
        let finished = tasks.filter { $0.ended != nil && $0.shelf != nil }.sorted { $0.ended! < $1.ended! }
        for task in finished.dropLast(Self.finishedLimit) {
            tell(of: task)
            end(task)
        }
    }

    /// It is about to be forgotten: keep how it ended for whoever started it.
    private func tell(of task: BackgroundTask, closed: Bool = false) {
        if closed { notify(of: task, closed: true) }
        guard let starter = task.starter, !task.isReported else { return }
        untold.append((starter, task.ending(closed: closed)))
        untold.removeFirst(max(0, untold.count - 200))
    }

    private func notify(of task: BackgroundTask, closed: Bool = false) {
        guard task.notifies else { return }
        task.notifies = false
        let isInView = NSApp.isActive && window?.isKeyWindow == true && current?.allPanels().contains { $0 === task.panel } == true
        guard !isInView else { return }
        let folder = task.terminal.workingDirectory.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? ""
        Notifier.shared.post(.init(
            pane: task.panel.id, title: "\(task.title.prefix(80)) \(task.ending(closed: closed).text)", body: task.name == nil ? folder : task.command
        ))
    }

    func removeOldLogs() { TaskLog.removeOld(keeping: tasks.compactMap(\.log)) }
}
