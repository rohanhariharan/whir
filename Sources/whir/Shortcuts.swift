import AppKit

/// The keys for what is in Whir's menus, and the ones you chose instead.
@MainActor
enum Shortcuts {
    struct Keys: Equatable {
        /// What the key types by itself, so Shift is always written apart.
        var key: String
        var flags: NSEvent.ModifierFlags
        /// Where the key is, when it was pressed rather than written down.
        var code: UInt16?

        static func == (a: Keys, b: Keys) -> Bool { a.key == b.key && a.flags == b.flags }

        static let used: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

        init(key: String, flags: NSEvent.ModifierFlags) {
            // A capital letter asks for Shift by itself, and + is Shift and =.
            let shifted = key != key.lowercased() || key == "+"
            self.key = key == "+" ? "=" : key.lowercased()
            self.flags = flags.intersection(Self.used).union(shifted ? .shift : [])
        }

        init?(_ event: NSEvent) {
            guard let key = event.characters(byApplyingModifiers: []), !key.isEmpty else { return nil }
            self.init(key: key, flags: event.modifierFlags)
            code = event.keyCode
        }

        init?(saved: String) {
            let parts = saved.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2, let flags = UInt(parts[0]), !parts[1].isEmpty else { return nil }
            self.init(key: parts[1], flags: .init(rawValue: flags))
        }

        var saved: String { "\(flags.rawValue):\(key)" }

        /// Anything less would take a key away from the programs in the panes.
        var isAllowed: Bool {
            flags.contains(.command) || (flags.contains(.control) && !flags.isDisjoint(with: [.option, .shift]))
        }
    }

    private static let key = "whir.shortcuts"
    static let changed = Notification.Name("whir.shortcutsChanged")

    /// By what they do. Empty means none.
    private static var chosen: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue.isEmpty ? nil : newValue, forKey: key) }
    }
    private static var usual: [String: (key: String, flags: NSEvent.ModifierFlags)] = [:]
    /// What each is by default as text, to find it in a button's label.
    private static var written: [String: NSMenuItem] = [:]

    static var isChanged: Bool { !chosen.isEmpty }

    private static func all(_ menu: NSMenu? = NSApp.mainMenu) -> [NSMenuItem] {
        (menu?.items ?? []).flatMap { $0.submenu.map(all) ?? [$0] }
    }

    /// One of Whir's own, with one thing it does. The numbers for sessions go
    /// together, and the system's own stay as people know them.
    static func canChange(_ item: NSMenuItem) -> Bool {
        item.target is AppDelegate && item.action != #selector(AppDelegate.goToSession(_:)) && !item.isHidden
    }

    private static func name(_ item: NSMenuItem) -> String { item.action.map(NSStringFromSelector) ?? "" }

    /// Once the menus are made.
    static func start() {
        for item in all() where canChange(item) {
            usual[name(item)] = (item.keyEquivalent, item.keyEquivalentModifierMask)
            if !item.keyEquivalent.isEmpty { written[item.shortcutText] = item }
        }
        apply()
    }

    private static func apply() {
        let chosen = chosen
        for item in all() {
            guard let usual = usual[name(item)] else { continue }
            let own = chosen[name(item)]
            if item.isHidden {
                // A second way to press the usual one.
                item.allowsKeyEquivalentWhenHidden = own == nil
            } else if let own {
                let keys = Keys(saved: own)
                item.keyEquivalent = keys?.key ?? ""
                item.keyEquivalentModifierMask = keys?.flags ?? []
            } else {
                item.keyEquivalent = usual.key
                item.keyEquivalentModifierMask = usual.flags
            }
        }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// What already has these keys.
    static func owner(of keys: Keys, besides item: NSMenuItem?) -> String? {
        all().first {
            $0 !== item && !$0.keyEquivalent.isEmpty && (!$0.isHidden || $0.allowsKeyEquivalentWhenHidden)
                && !(item != nil && name($0) == name(item!))
                && Keys(key: $0.keyEquivalent, flags: $0.keyEquivalentModifierMask) == keys
        }.map { $0.action == #selector(AppDelegate.goToSession(_:)) ? "Go to Session \($0.tag + 1)" : $0.title }
    }

    /// Nil for none.
    static func set(_ keys: Keys?, for item: NSMenuItem) {
        let usual = usual[name(item)]
        let isUsual = keys == usual.flatMap { $0.key.isEmpty ? nil : Keys(key: $0.key, flags: $0.flags) }
        chosen[name(item)] = isUsual ? nil : keys?.saved ?? ""
        apply()
    }

    static func reset() {
        chosen = [:]
        apply()
    }

    /// The keys that do now what `text` does by default, such as "⌘T". Empty if
    /// none do.
    static func now(_ text: String) -> String { written[text]?.shortcutText ?? text }

    /// "New session (⌘T)", with the keys it has now.
    static func label(_ label: String) -> String {
        guard label.hasSuffix(")"), let open = label.lastIndex(of: "(") else { return label }
        let keys = now(String(label[label.index(after: open)...].dropLast()))
        let words = label[..<open].trimmingCharacters(in: .whitespaces)
        return keys.isEmpty ? words : "\(words) (\(keys))"
    }
}
