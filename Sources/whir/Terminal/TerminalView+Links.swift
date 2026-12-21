import AppKit

/// An address on screen and the cells that show it.
struct TerminalLink: Equatable {
    var address: String
    var row: Int
    var columns: [Int: ClosedRange<Int>]

    static func == (a: TerminalLink, b: TerminalLink) -> Bool {
        a.address == b.address && a.row == b.row && a.columns == b.columns
    }
}

extension TerminalView {
    func link(at cell: GridPoint) -> TerminalLink? {
        guard cell.x >= 0, cell.y >= 0, cell.x < snapshot.cols, cell.y < snapshot.rows else { return nil }
        if let address = ghostty?.attachedLink(at: cell), Self.isOpenable(address) {
            // Everything beside it that goes to the same place.
            var first = cell.x, last = cell.x
            while first > 0, ghostty?.attachedLink(at: GridPoint(x: first - 1, y: cell.y)) == address { first -= 1 }
            while last < snapshot.cols - 1,
                  ghostty?.attachedLink(at: GridPoint(x: last + 1, y: cell.y)) == address { last += 1 }
            return TerminalLink(address: address, row: cell.y, columns: [cell.y: first...last])
        }
        return writtenLink(at: cell)
    }

    /// An address written out in the text, following it across wrapped rows.
    private func writtenLink(at cell: GridPoint) -> TerminalLink? {
        var top = cell.y, bottom = cell.y
        while top > 0, snapshot.wraps[top - 1] { top -= 1 }
        while bottom < snapshot.rows - 1, snapshot.wraps[bottom] { bottom += 1 }

        var line = ""
        var places: [GridPoint] = []
        for y in top...bottom {
            for x in 0..<snapshot.cols where !snapshot[x, y].continuation {
                let text = Unicode.Scalar(snapshot[x, y].codepoint).map { String(Character($0)) } ?? " "
                line += text
                // Matches are counted in UTF-16, and some characters take two.
                places += Array(repeating: GridPoint(x: x, y: y), count: text.utf16.count)
            }
        }

        for range in Self.addresses(in: line) {
            let cells = places[range.location..<(range.location + range.length)]
            guard cells.contains(cell) || cells.contains(GridPoint(x: cell.x - 1, y: cell.y)) && snapshot[cell.x, cell.y].continuation
            else { continue }
            var columns: [Int: ClosedRange<Int>] = [:]
            for place in cells {
                let row = columns[place.y] ?? place.x...place.x
                columns[place.y] = min(row.lowerBound, place.x)...max(row.upperBound, place.x)
            }
            return TerminalLink(address: (line as NSString).substring(with: range), row: top, columns: columns)
        }
        return nil
    }

    private static let pattern = try! NSRegularExpression(
        pattern: #"(?:https?://|file://|mailto:)[^\s<>"'`{}|\\^]+"#, options: .caseInsensitive
    )

    /// Addresses in a line, without the punctuation of the sentence around them.
    static func addresses(in line: String) -> [NSRange] {
        let text = line as NSString
        return pattern.matches(in: line, range: NSRange(location: 0, length: text.length)).compactMap { match in
            var found = text.substring(with: match.range)
            while let last = found.last {
                let pairs: [Character: Character] = [")": "(", "]": "["]
                if let opening = pairs[last] {
                    // A bracket stays if it was opened inside the address.
                    guard found.filter({ $0 == last }).count > found.filter({ $0 == opening }).count else { break }
                } else if !".,;:!?*".contains(last) {
                    break
                }
                found.removeLast()
            }
            return found.contains(":") && !found.hasSuffix("//") && isOpenable(found)
                ? NSRange(location: match.range.location, length: found.utf16.count) : nil
        }
    }

    /// Anything can print a link, so only kinds that can't do harm are opened.
    private static func isOpenable(_ address: String) -> Bool {
        guard let scheme = URL(string: address)?.scheme?.lowercased() else { return false }
        return ["http", "https", "mailto", "file"].contains(scheme)
    }

    func open(_ link: TerminalLink) {
        guard let url = URL(string: link.address), Self.isOpenable(link.address) else { return }
        // Opening a file could run it, so it is only pointed out in Finder.
        // One from another computer isn't about a file here.
        if url.isFileURL { if host == nil { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
        // A server over there can only be reached through Whir, so it opens in a pane.
        else if host != nil, PortTunnels.isLocal(url) { onOpenPage?(url) }
        else { NSWorkspace.shared.open(url) }
    }

    @objc func openLink(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        open(TerminalLink(address: address, row: 0, columns: [:]))
    }

    @objc func openLinkInPane(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String, let url = URL(string: address) else { return }
        onOpenPage?(url)
    }

    @objc func copyLink(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address, forType: .string)
    }
}
