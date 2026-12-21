import AppKit

/// A session to open again by name: its panes, how they are split, the folder
/// each is in and what to run there.
struct SavedLayout: Codable, Equatable {
    var name: String
    var root: Layout.Node

    /// Commands and addresses can hold secrets, so only you can read the file.
    /// A test keeps its own.
    private static let file: URL = ProcessInfo.processInfo.environment["WHIR_BACKGROUND"] == nil
        ? Control.directory.appendingPathComponent("layouts.json")
        : URL(fileURLWithPath: Control.serverPath).deletingPathExtension().appendingPathExtension("layouts.json")

    static var all: [SavedLayout] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([SavedLayout].self, from: $0) } ?? []
    }

    private static func write(_ layouts: [SavedLayout]) throws {
        let data = try JSONEncoder().encode(layouts), fresh = file.path + ".new"
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: fresh, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(fresh, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// One with the same name makes way.
    func save() throws {
        try Self.write((Self.all.filter { $0.name != name } + [self]).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    static func delete(_ name: String) throws { try write(all.filter { $0.name != name }) }
}

extension Layout.Node {
    /// Without anything that belongs to the panes it was taken from.
    /// `commands` says what each terminal should run, by its old name.
    func template(running commands: [String: String]) -> Layout.Node {
        var node = self
        if let pane {
            var fresh = Layout.Pane(kind: pane.kind, id: "")
            (fresh.folder, fresh.host, fresh.address, fresh.base, fresh.shellPath) = (pane.folder, pane.host, pane.address, pane.base, pane.shellPath)
            fresh.command = commands[pane.id].flatMap { $0.isEmpty ? nil : $0 }
            node.pane = fresh
        }
        node.halves = halves?.map { $0.template(running: commands) }
        return node
    }

    var panes: [Layout.Pane] { pane.map { [$0] } ?? (halves ?? []).flatMap(\.panes) }
}

extension TabHost {
    /// Asks for a name, and what to run in each terminal.
    func saveSessionAsLayout() {
        guard let window, let session = current, let root = session.arrangement?.root else { return NSSound.beep() }
        let terminals = root.panes.filter { $0.kind == .terminal }
        let rows = terminals.map { pane -> (folder: String, command: String) in
            let terminal = find(pane: pane.id)?.panel.terminal
            let folder = pane.host ?? pane.folder.map { (($0 as NSString).abbreviatingWithTildeInPath as NSString).lastPathComponent } ?? "~"
            return (folder, terminal?.runningCommand ?? "")
        }
        ask(for: LayoutForm(name: "", rows: rows), panes: terminals.map(\.id), root: root, in: window)
    }

    private func ask(for form: LayoutForm, panes: [String], root: Layout.Node, in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = "Save this session as a layout"
        alert.informativeText = "Opening it makes a new session with the same panes and folders, and runs these commands."
        alert.accessoryView = form
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = form.name
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn, let self else { return }
            let name = form.name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let layout = SavedLayout(name: name, root: root.template(running: Dictionary(uniqueKeysWithValues: zip(panes, form.commands))))
            // Back to the form, as it was left.
            let again = { DispatchQueue.main.async { self.ask(for: form, panes: panes, root: root, in: window) } }
            if name.isEmpty { return again() }
            let save = {
                do { try layout.save() } catch {
                    let alert = NSAlert(error: error)
                    alert.beginSheetModal(for: window)
                }
            }
            guard SavedLayout.all.contains(where: { $0.name == name }) else { return save() }
            let question = NSAlert()
            question.messageText = "Replace “\(name)”?"
            question.informativeText = "There is a layout with that name already."
            question.addButton(withTitle: "Replace")
            question.addButton(withTitle: "Cancel")
            DispatchQueue.main.async {
                question.beginSheetModal(for: window) { $0 == .alertFirstButtonReturn ? save() : again() }
            }
        }
    }

    @discardableResult
    func open(_ layout: SavedLayout) -> Session? {
        guard workspaces.indices.contains(activeWorkspace) else { return nil }
        let session = Session(frame: content.bounds, Layout.Group(root: layout.root, focused: nil), agents: false)
        adopt(session)
        workspaces[activeWorkspace].sessions.append(session)
        workspaces[activeWorkspace].collapsed = false
        select(workspace: activeWorkspace, session: workspaces[activeWorkspace].sessions.count - 1)
        // Every shell starts now, so that it runs what it should.
        session.layoutSubtreeIfNeeded()
        return session
    }
}

/// A name, and a line for each terminal.
private final class LayoutForm: NSView {
    let name = NSTextField()
    private let fields: [NSTextField]
    var commands: [String] { fields.map { $0.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) } }

    init(name: String, rows: [(folder: String, command: String)]) {
        fields = rows.map { row in
            let field = NSTextField()
            field.stringValue = row.command
            field.placeholderString = "Just a shell"
            return field
        }
        let height: CGFloat = 30, labels: CGFloat = 110
        super.init(frame: NSRect(x: 0, y: 0, width: 360, height: CGFloat(rows.count + 1) * height))
        self.name.stringValue = name
        self.name.placeholderString = "frontend"
        for (index, (title, field)) in ([("Name", self.name)] + zip(rows.map(\.folder), fields)).enumerated() {
            let y = bounds.height - CGFloat(index + 1) * height
            let label = NSTextField(labelWithString: title)
            label.alignment = .right
            label.lineBreakMode = .byTruncatingMiddle
            label.frame = NSRect(x: 0, y: y + 3, width: labels, height: 18)
            field.frame = NSRect(x: labels + 8, y: y + 1, width: bounds.width - labels - 8, height: 23)
            field.cell?.isScrollable = true
            field.cell?.usesSingleLineMode = true
            field.setAccessibilityLabel(index == 0 ? title : "Command in \(title)")
            addSubview(label)
            addSubview(field)
        }
        let order = [self.name] + fields
        for (field, next) in zip(order, order.dropFirst()) { field.nextKeyView = next }
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

/// File, Layouts: the ones there are, filled in as it opens.
final class LayoutsMenu: NSObject, NSMenuDelegate {
    private let tabs: () -> TabHost?
    let menu = NSMenu(title: "Layouts")

    init(_ tabs: @escaping () -> TabHost?) {
        self.tabs = tabs
        super.init()
        menu.delegate = self
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let layouts = SavedLayout.all
        guard !layouts.isEmpty else {
            menu.addItem(withTitle: "None Saved", action: nil, keyEquivalent: "")
            return
        }
        let bin = NSMenu()
        for layout in layouts {
            for (menu, action) in [(menu, #selector(open(_:))), (bin, #selector(delete(_:)))] {
                let item = menu.addItem(withTitle: layout.name, action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = layout.name
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Delete", action: nil, keyEquivalent: "").submenu = bin
    }

    @objc private func open(_ item: NSMenuItem) {
        guard let name = item.representedObject as? String, let layout = SavedLayout.all.first(where: { $0.name == name }) else { return }
        tabs()?.open(layout)
    }

    @objc private func delete(_ item: NSMenuItem) {
        guard let name = item.representedObject as? String else { return }
        let alert = NSAlert()
        alert.messageText = "Delete the layout “\(name)”?"
        alert.informativeText = "Sessions you opened with it stay open."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do { try SavedLayout.delete(name) } catch { NSAlert(error: error).runModal() }
    }
}
