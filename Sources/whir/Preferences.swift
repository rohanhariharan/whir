import Foundation

/// Settings that are not about sound.
enum Preferences {
    private static let optionKey = "whir.keyboard.optionIsMeta"

    /// Option either types accents and symbols, as it does everywhere on a Mac,
    /// or acts as Meta for shortcuts in shells and editors. It can't do both.
    static var optionIsMeta: Bool {
        get { UserDefaults.standard.bool(forKey: optionKey) }
        set { UserDefaults.standard.set(newValue, forKey: optionKey) }
    }

    private static let controlKey = "whir.agents.allowsControl"

    /// Whether commands are answered at all.
    static var allowsControl: Bool {
        get { UserDefaults.standard.object(forKey: controlKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: controlKey) }
    }

    static func registerDefaults() {
        // Holding a key in a terminal repeats it. The accent menu would stop that.
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
    }
}
