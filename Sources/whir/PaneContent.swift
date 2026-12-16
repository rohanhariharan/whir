import AppKit

/// What a panel can hold: a terminal, a browser or a document. The panel, the
/// split tree and the sidebar only know this much about them.
protocol PaneContent: NSView {
    /// The keyboard arrived here, by a click or otherwise.
    var onFocus: (() -> Void)? { get set }
    /// Nothing left to show: the shell exited, or a page closed its own window.
    var onExit: (() -> Void)? { get set }
    /// Where typing should go when this panel is chosen.
    var keyboardTarget: NSView { get }
    /// The folder a panel opened from here starts in.
    var workingDirectory: String? { get }
    var title: String { get }

    /// Let go of the process or page behind it.
    func shutDown()
    /// Panes have stopped moving.
    func settle()

    var onSearch: ((_ current: Int?, _ total: Int) -> Void)? { get set }
    func look(for text: String)
    func selectMatch(older: Bool)
    func endSearch()
}

/// Short names for the things an agent can point at: `p3`, `s1`, `w1`. Never
/// reused while the app runs, so an old name can't reach a newer panel.
enum ShortID {
    private static var counters: [String: Int] = [:]

    static func next(_ kind: String) -> String {
        counters[kind, default: 0] += 1
        return "\(kind)\(counters[kind]!)"
    }

    static func isOne(_ name: String, _ kind: String) -> Bool {
        name.hasPrefix(kind) && name.dropFirst(kind.count).wholeMatch(of: #/[1-9][0-9]{0,8}/#) != nil
    }

    /// A name from before that something still goes by.
    static func take(_ name: String, _ kind: String) {
        guard isOne(name, kind), let number = Int(name.dropFirst(kind.count)) else { return }
        counters[kind] = max(counters[kind, default: 0], number)
    }
}
