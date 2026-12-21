import AppKit

/// Starting an agent in a copy of the project, and finishing with the copy.
extension TabHost {
    // MARK: - What is in one

    static func holds(_ folder: String, _ path: String) -> Bool {
        func real(_ path: String) -> String { realpath(path, nil).map { defer { free($0) }; return String(cString: $0) } ?? path }
        let folder = real(folder), path = real(path)
        return path == folder || path.hasPrefix(folder + "/")
    }

    private func panels(in folder: String) -> [PanelView] {
        let boxes = Set(Boxes.boxes(for: folder))
        return (workspaces.flatMap(\.sessions) + tasks.compactMap(\.shelf)).flatMap { $0.allPanels() }.filter { panel in
            // A pane on a box made for the folder is in it, wherever its shell is.
            if let box = panel.terminal?.host?.box, boxes.contains(box) { return true }
            // A page in the browser has nothing to do with the folder.
            guard panel.browser == nil, let path = panel.reader?.file.path ?? panel.project?.folder ?? panel.content.workingDirectory else { return false }
            return Self.holds(folder, path)
        }
    }

    func terminals(in folder: String) -> [TerminalView] { panels(in: folder).compactMap(\.terminal) }

    /// Its panes have nowhere to be once the folder goes, so ⇧⌘T isn't offered
    /// them back. Waits for what ran there to end, so it can't write any more.
    func closeEverything(in folder: String) async {
        let ending = panels(in: folder)
        let processes = ending.compactMap { $0.terminal?.session.foregroundID() }
        for panel in ending {
            if let task = task(of: panel) { end(task) }
            else if let place = find(pane: panel.id) { place.session.close(panel, byHand: false) }
        }
        for _ in 0..<60 where processes.contains(where: { kill($0, 0) == 0 }) { try? await Task.sleep(nanoseconds: 50_000_000) }
    }

    // MARK: - Starting

    /// A session in the copy. Returns the name of its pane.
    @discardableResult
    func openWorktree(_ tree: Worktrees.Tree, running command: String?, inBox box: String? = nil, beside pane: String? = nil, show: Bool) -> String {
        let workspace = pane.flatMap { find(pane: $0) }.flatMap { place(of: $0.session)?.workspace } ?? activeWorkspace
        let host = box.map(Boxes.host)
        let terminal = TerminalView(directory: tree.path, host: host)
        let session = addSession(terminal, to: workspace, show: show)
        // In a box the shell starts at home, so it goes to the copy first.
        let start = host.flatMap(Boxes.startLine)
        let line = [start, command].compactMap { $0 }.joined(separator: " && ")
        if !line.isEmpty { terminal.run(line) }
        return session.allPanels()[0].id
    }

    private static let lastAgent = "whir.worktree.agent"

    func newWorktree() {
        guard let window, let folder = current?.focused?.content.workingDirectory else { return }
        Task { @MainActor in
            do {
                let trees = try await Worktrees.find(in: folder)
                let base = try await trees.startingBranch()
                let path = await CodingAgent.searchPath()
                let agents = CodingAgent.known.filter { $0.isInstalled(in: path) }
                let last = UserDefaults.standard.string(forKey: Self.lastAgent)
                let stem = (agents.first { $0.command == last } ?? agents.first)?.command ?? "work"
                askForWorktree(trees, base: base, agents: agents, chosen: last, name: await trees.freeName(stem), in: window)
            } catch { complain(error, in: window) }
        }
    }

    private func askForWorktree(_ trees: Worktrees, base: String, agents: [CodingAgent], chosen: String?, name: String, in window: NSWindow) {
        let form = WorktreeForm(agents: agents, chosen: chosen, name: name)
        let alert = NSAlert()
        alert.messageText = "New agent in a worktree"
        let project = (trees.main as NSString).lastPathComponent
        alert.informativeText = "It gets its own copy of \(project) on its own branch\(base.isEmpty ? "" : ", starting from \(base)"). "
            + "Changes you haven't committed, and files git ignores, stay behind."
        alert.accessoryView = form
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = form.field
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn, let self else { return }
            let agent = form.agent, inBox = form.inBox
            UserDefaults.standard.set(agent?.command ?? "", forKey: Self.lastAgent)
            if form.boxSwitch != nil { UserDefaults.standard.set(inBox, forKey: "whir.worktree.box") }
            Task { @MainActor in
                do {
                    let tree = try await trees.add(Worktrees.branchName(from: form.field.stringValue))
                    var box: String?
                    if inBox {
                        let name = Boxes.freeName(from: tree.branch.isEmpty ? (tree.path as NSString).lastPathComponent : tree.branch)
                        box = try await Boxes.startInBackground(name, folder: tree.path).name
                    }
                    self.openWorktree(tree, running: agent?.command, inBox: box, show: true)
                } catch {
                    // Back to the form, as it was left, once this is read.
                    self.complain(error, in: window) {
                        self.askForWorktree(trees, base: base, agents: agents, chosen: agent?.command ?? "", name: form.field.stringValue, in: window)
                    }
                }
            }
        }
    }

    // MARK: - Finishing

    /// The pane in front is in a copy of its project.
    var isInWorktree: Bool { current?.focused?.content.workingDirectory.flatMap(Checkout.of)?.isLinked == true }

    func finishWorktree() {
        guard let window, let folder = current?.focused?.content.workingDirectory else { return }
        Task { @MainActor in
            do {
                let trees = try await Worktrees.find(in: folder)
                let tree = try await trees.tree(trees.here)
                guard !tree.isMain else { throw CommandError("This pane isn't in a worktree.") }
                askToFinish(tree, try await trees.standing(of: tree), trees, in: window)
            } catch { complain(error, in: window) }
        }
    }

    private func askToFinish(_ tree: Worktrees.Tree, _ standing: Worktrees.Standing, _ trees: Worktrees, in window: NSWindow) {
        let name = tree.branch.isEmpty ? (tree.path as NSString).lastPathComponent : tree.branch
        let base = tree.base.isEmpty ? "any other branch" : tree.base
        let canMerge = standing.ahead > 0 && standing.uncommitted == 0 && !tree.base.isEmpty && !tree.branch.isEmpty
        let alert = NSAlert()
        alert.messageText = "Finish \(name)?"
        var words: String
        if standing.isSafe { words = "Everything in it is already in \(base)." }
        else if standing.uncommitted == 0 { words = "It has \(standing.words) that \(tree.base.isEmpty ? "no other branch has" : "\(base) doesn't")." }
        else { words = "It has \(standing.words) that \(tree.base.isEmpty ? "no other branch has" : "\(base) doesn't"). Changes have to be committed before they can be merged." }
        let running = programs(in: tree.path)
        if !running.isEmpty { words += " \(ListFormatter.localizedString(byJoining: running)) \(running.count == 1 ? "is" : "are") still running there, and deleting the worktree stops \(running.count == 1 ? "it" : "them")." }
        let boxes = Boxes.boxes(for: tree.path)
        if !boxes.isEmpty { words += " Deleting it removes its box, \(ListFormatter.localizedString(byJoining: boxes)), too." }
        alert.informativeText = words

        var answers: [() -> Void] = []
        if canMerge {
            alert.addButton(withTitle: "Merge into \(tree.base)")
            answers.append { [weak self] in self?.merge(tree, trees, in: window) }
        }
        let delete = alert.addButton(withTitle: standing.isSafe ? "Delete Worktree" : "Delete Worktree…")
        delete.hasDestructiveAction = true
        answers.append { [weak self] in self?.delete(tree, seen: standing, trees, in: window) }
        // Return never deletes work that is nowhere else.
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\u{1b}"
        if !canMerge, !standing.isSafe { delete.keyEquivalent = "" }
        answers.append {}
        alert.beginSheetModal(for: window) { answer in
            let index = answer.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if answers.indices.contains(index) { DispatchQueue.main.async(execute: answers[index]) }
        }
    }

    private func merge(_ tree: Worktrees.Tree, _ trees: Worktrees, in window: NSWindow) {
        Task { @MainActor in
            do {
                try await trees.merge(tree)
                // Merged, so this asks about a copy with nothing left in it.
                askToFinish(tree, try await trees.standing(of: tree), trees, in: window)
            } catch { complain(error, in: window) }
        }
    }

    private func delete(_ tree: Worktrees.Tree, seen: Worktrees.Standing, _ trees: Worktrees, in window: NSWindow) {
        // A branch that was there before Whir is kept, so only files can go.
        let keepsBranch = !tree.isOurs && !tree.branch.isEmpty
        let lost = Worktrees.Standing(uncommitted: seen.uncommitted, ahead: keepsBranch ? 0 : seen.ahead, tip: seen.tip)
        let go = { [weak self] (discarding: Bool) in
            Task { @MainActor in
                do {
                    // An agent may have gone on working behind the question.
                    let now = try await trees.standing(of: tree)
                    guard now == seen else { self?.askToFinish(tree, now, trees, in: window); return }
                    await self?.closeEverything(in: tree.path)
                    try await trees.remove(tree, discarding: discarding)
                    _ = await Boxes.removeInBackground(for: tree.path)
                    self?.refresh()
                } catch { self?.complain(error, in: window) }
            }
        }
        guard !lost.isSafe else { _ = go(false); return }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Delete \(lost.words)?"
        alert.informativeText = "\(lost.ahead + lost.uncommitted == 1 ? "It is" : "They are") only in \(tree.branch.isEmpty ? "this worktree" : tree.branch), and nothing brings \(lost.ahead + lost.uncommitted == 1 ? "it" : "them") back."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { answer in
            if answer == .alertSecondButtonReturn { _ = go(true) }
        }
    }

    private func programs(in folder: String) -> [String] {
        var names: [String] = []
        for terminal in terminals(in: folder) {
            let main = terminal.host?.box == nil ? terminal.editor?.program ?? terminal.program : terminal.busyWith
            for name in [main].compactMap({ $0 }) + terminal.session.backgroundPrograms() where !names.contains(name) { names.append(name) }
        }
        return names
    }

    private func complain(_ error: Error, in window: NSWindow, then: @escaping () -> Void = {}) {
        let words = (error as? CommandError)?.message ?? error.localizedDescription
        let alert = NSAlert()
        alert.messageText = "That didn't work"
        alert.informativeText = words.prefix(1).uppercased() + words.dropFirst() + (words.hasSuffix(".") ? "" : ".")
        alert.beginSheetModal(for: window) { _ in DispatchQueue.main.async(execute: then) }
    }
}

/// Which agent, and what its branch is called.
private final class WorktreeForm: NSView {
    let field = NSTextField()
    private let picker = NSPopUpButton()
    private let agents: [CodingAgent]
    /// Only where boxes can run.
    let boxSwitch: NSButton? = Boxes.unavailable == nil ? NSButton(checkboxWithTitle: "In a box", target: nil, action: nil) : nil
    var inBox: Bool { boxSwitch?.state == .on }

    /// Nil for a plain shell.
    var agent: CodingAgent? { agents[safe: picker.indexOfSelectedItem] }

    init(agents: [CodingAgent], chosen: String?, name: String) {
        self.agents = agents
        let extra: CGFloat = Boxes.unavailable == nil ? 26 : 0
        super.init(frame: NSRect(x: 0, y: 0, width: 260, height: 58 + extra))
        picker.addItems(withTitles: agents.map(\.name) + ["No agent"])
        picker.selectItem(at: agents.firstIndex { $0.command == chosen } ?? (chosen == "" ? agents.count : 0))
        field.stringValue = name
        field.placeholderString = "fix-checkout"
        for (index, (title, control)) in [("Agent", picker as NSView), ("Branch", field)].enumerated() {
            let label = NSTextField(labelWithString: title)
            label.alignment = .right
            label.frame = NSRect(x: 0, y: (index == 0 ? 35 : 3) + extra, width: 54, height: 18)
            control.frame = NSRect(x: 62, y: (index == 0 ? 31 : 1) + extra, width: 198, height: index == 0 ? 26 : 23)
            control.setAccessibilityLabel(title)
            addSubview(label)
            addSubview(control)
        }
        picker.nextKeyView = field
        if let boxSwitch {
            boxSwitch.state = UserDefaults.standard.bool(forKey: "whir.worktree.box") ? .on : .off
            boxSwitch.toolTip = "A Linux VM with only this worktree in it. Claude Code, OpenCode and Codex are there."
            boxSwitch.frame = NSRect(x: 60, y: 0, width: 200, height: 20)
            addSubview(boxSwitch)
            field.nextKeyView = boxSwitch
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}
