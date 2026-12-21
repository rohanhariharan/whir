import AppKit

/// Settings that are not about sound.
enum Preferences {
    private static let defaults = UserDefaults.standard
    private static let optionKey = "whir.keyboard.optionIsMeta"

    /// Option either types accents and symbols, as it does everywhere on a Mac,
    /// or acts as Meta for shortcuts in shells and editors. It can't do both.
    static var optionIsMeta: Bool {
        get { defaults.bool(forKey: optionKey) }
        set { defaults.set(newValue, forKey: optionKey) }
    }

    private static let controlKey = "whir.agents.allowsControl"

    /// Whether commands are answered at all.
    static var allowsControl: Bool {
        get { defaults.object(forKey: controlKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: controlKey) }
    }

    private static let welcomedKey = "whir.welcomed"

    /// The welcome has been gone through or skipped.
    static var isWelcomed: Bool {
        get { defaults.bool(forKey: welcomedKey) }
        set { defaults.set(newValue, forKey: welcomedKey) }
    }

    /// Whether this is somebody's first time. Whoever has used Whir before the
    /// welcome existed has left some setting behind, and doesn't need one.
    /// Asked before anything else is saved, and remembered: quitting halfway
    /// brings the welcome back.
    static func needsWelcome() -> Bool {
        if defaults.object(forKey: welcomedKey) == nil {
            let saved = defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName) ?? [:]
            isWelcomed = saved.keys.contains { $0.hasPrefix("whir.") }
        }
        return !isWelcomed
    }

    /// What a file chosen in a project opens in.
    enum FileOpener: String, CaseIterable {
        case viewer, nano
    }

    private static let openerKey = "whir.files.opener"

    static var fileOpener: FileOpener {
        get { defaults.string(forKey: openerKey).flatMap(FileOpener.init) ?? .viewer }
        set { defaults.set(newValue.rawValue, forKey: openerKey) }
    }

    /// What becomes of terminals when Whir quits.
    enum Quitting: String, CaseIterable {
        case ask, keep, stop
    }

    private static let quittingKey = "whir.quitting"
    private static let reopensAgentsKey = "whir.reopensAgents"
    private static let asksBeforeClosingKey = "whir.asksBeforeClosing"

    /// Closing a pane or session by hand with a program still running in it
    /// asks first.
    static var asksBeforeClosing: Bool {
        get { defaults.object(forKey: asksBeforeClosingKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: asksBeforeClosingKey) }
    }

    /// What happens when a program asks to read the clipboard.
    enum ClipboardReading: String { case ask, never }

    static var clipboardReading: ClipboardReading {
        get { defaults.string(forKey: "whir.clipboard.reading").flatMap(ClipboardReading.init) ?? .ask }
        set { defaults.set(newValue.rawValue, forKey: "whir.clipboard.reading") }
    }

    /// After a restart, agents open their conversations again in new shells.
    static var reopensAgents: Bool {
        get { defaults.object(forKey: reopensAgentsKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: reopensAgentsKey) }
    }

    /// The shell new terminals run, by path. Nil for your login shell.
    static var shell: String? {
        get { defaults.string(forKey: "whir.shell") }
        set { defaults.set(newValue, forKey: "whir.shell") }
    }

    /// Shells on other computers run in tmux, where there is one.
    static var keepsRemote: Bool {
        get { defaults.object(forKey: "whir.keepsRemote") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "whir.keepsRemote") }
    }

    /// Shells closed here that may still be running, by computer, to end when it
    /// is next connected to.
    static var leftBehind: [String: [String]] {
        get { defaults.dictionary(forKey: "whir.leftBehind") as? [String: [String]] ?? [:] }
        set { defaults.set(newValue.filter { !$0.value.isEmpty }.mapValues { Array($0.suffix(50)) }, forKey: "whir.leftBehind") }
    }

    static var quitting: Quitting {
        get { defaults.string(forKey: quittingKey).flatMap(Quitting.init) ?? .ask }
        set { defaults.set(newValue.rawValue, forKey: quittingKey) }
    }

    // MARK: - Appearance

    enum Appearance: String, CaseIterable {
        case system, light, dark

        var name: NSAppearance.Name? {
            switch self {
            case .system: return nil
            case .light: return .aqua
            case .dark: return .darkAqua
            }
        }
    }

    private static let appearanceKey = "whir.appearance"

    static var appearance: Appearance {
        get { defaults.string(forKey: appearanceKey).flatMap(Appearance.init) ?? .system }
        set {
            defaults.set(newValue.rawValue, forKey: appearanceKey)
            applyAppearance()
        }
    }

    static func applyAppearance() {
        NSApp.appearance = appearance.name.flatMap { NSAppearance(named: $0) }
    }

    private static let colorSchemeKey = "whir.theme"

    /// The theme's id. Its dark or light version shows, as the appearance says.
    static var colorScheme: String {
        get { defaults.string(forKey: colorSchemeKey) ?? ColorScheme.whir.id }
        set {
            guard newValue != colorScheme else { return }
            defaults.set(newValue, forKey: colorSchemeKey)
            repaintEverything()
        }
    }

    /// Every view draws its colours again, as if the appearance had changed,
    /// which is where each of them reads the theme.
    static func repaintEverything() {
        func repaint(_ view: NSView) {
            view.viewDidChangeEffectiveAppearance()
            view.needsDisplay = true
            view.subviews.forEach(repaint)
        }
        for window in NSApp.windows {
            if let frame = window.contentView?.superview ?? window.contentView { repaint(frame) }
        }
        NotificationCenter.default.post(name: themeChanged, object: nil)
    }

    static let themeChanged = Notification.Name("whir.themeChanged")

    // MARK: - Terminal text

    /// Posted when terminals need to measure their text again.
    static let textChanged = Notification.Name("whir.textChanged")

    private static let familyKey = "whir.text.family"
    private static let sizeKey = "whir.text.size"
    private static let spacingKey = "whir.text.lineSpacing"
    private static let ligaturesKey = "whir.text.ligatures"

    static let textSizes: ClosedRange<Double> = 9...28
    static let defaultTextSize = 13.0
    static let lineSpacings: ClosedRange<Double> = 1...1.6
    /// A little more than the font asks for: dense output stays readable.
    static let defaultLineSpacing = 1.1

    /// The font family, or nil for the one Whir comes with.
    static var textFamily: String? {
        get { defaults.string(forKey: familyKey) }
        set { set(newValue, familyKey) }
    }

    static var textSize: Double {
        get { number(sizeKey, in: textSizes) ?? defaultTextSize }
        set { set(newValue, sizeKey) }
    }

    /// How tall a line is, as a multiple of what the font asks for.
    static var lineSpacing: Double {
        get { number(spacingKey, in: lineSpacings) ?? defaultLineSpacing }
        set { set(newValue, spacingKey) }
    }

    /// Whether symbols such as => are drawn joined, in fonts that can.
    static var ligatures: Bool {
        get { defaults.object(forKey: ligaturesKey) as? Bool ?? true }
        set { set(newValue, ligaturesKey) }
    }

    private static func set(_ value: Any?, _ key: String) {
        defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: textChanged, object: nil)
    }

    /// Kept in range, since `defaults write` can put anything here.
    private static func number(_ key: String, in range: ClosedRange<Double>) -> Double? {
        guard defaults.object(forKey: key) != nil else { return nil }
        let value = defaults.double(forKey: key)
        return value > 0 ? min(max(value, range.lowerBound), range.upperBound) : nil
    }

    static func registerDefaults() {
        // Holding a key in a terminal repeats it. The accent menu would stop that.
        defaults.register(defaults: ["ApplePressAndHoldEnabled": false])
    }
}
