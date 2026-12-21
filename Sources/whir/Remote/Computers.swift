import AppKit

extension RemoteHost {
    /// Where a name leads, if ssh's file says.
    var place: String { address.map { (user.map { $0 + "@" } ?? "") + $0 } ?? user ?? "" }
}

extension TabHost {
    /// The computers ssh knows by name, and whichever one you type.
    func chooseComputer() {
        func item(_ host: RemoteHost) -> PaletteItem {
            PaletteItem(title: host.destination, symbol: "network") { [weak self] in self?.connect(to: host) }
        }
        // By name alone, so that everything else ssh has been told counts too.
        let running = Set(Boxes.running().map(\.name))
        let boxes = Boxes.all().map { name -> PaletteItem in
            let folder = Boxes.sharedFolder(of: name).map { ($0 as NSString).abbreviatingWithTildeInPath } ?? ""
            return PaletteItem(title: name, detail: folder + (running.contains(name) ? "" : " · stopped"), symbol: "cube") { [weak self] in
                self?.connect(to: Boxes.host(name))
            }
        }
        let known = boxes + RemoteHost.known().map { host -> PaletteItem in
            var shown = item(RemoteHost(name: host.name))
            shown.detail = host.place
            return shown
        }
        present(CommandPalette(items: known, placeholder: "Connect to a name or user@address") { text, show in
            let words = text.trimmingCharacters(in: .whitespaces)
            guard !words.isEmpty else { return show(known) }
            var found = known.compactMap { item in CommandPalette.score(words, item).map { (item, $0) } }.sorted { $0.1 > $1.1 }.map(\.0)
            if let host = RemoteHost(destination: words), !known.contains(where: { $0.title == words }) {
                // What you typed in full comes before a name it only resembles.
                found.insert(item(host), at: words.contains { "@.:".contains($0) } ? 0 : found.count)
            }
            show(found)
        }, as: .computers)
    }

    /// A session with its shell on another computer.
    func connect(to host: RemoteHost) {
        guard workspaces.indices.contains(activeWorkspace) else { return }
        let terminal = TerminalView(directory: nil, host: host)
        addSession(terminal, to: activeWorkspace, show: true)
        if let start = Boxes.startLine(for: host) { terminal.run(start) }
    }
}
