import AppKit

/// Whir's icon: a white pinwheel on the gradient, one in colour on black, or one
/// of glass. Normally the Mac's light or dark mode picks between the first two.
enum AppIcon: String, CaseIterable {
    case system, light, dark, glass

    private static let key = "whir.icon"

    var title: String {
        switch self {
        case .system: return "Match Mac"
        case .light: return "Default"
        case .dark: return "Dark"
        case .glass: return "Glass"
        }
    }

    static var current: AppIcon {
        get {
            // The two icons that 0.4 had are gone, and so are choices of them.
            UserDefaults.standard.string(forKey: key).flatMap(AppIcon.init) ?? .system
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            apply()
        }
    }

    /// Which of the pictures that comes to.
    private var shown: AppIcon { self == .system ? (Self.macIsDark ? .dark : .light) : self }

    /// Asked of the Mac rather than the app, which can have an appearance of its own.
    private static var macIsDark: Bool { UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark" }

    /// macOS has icon styles of its own, such as clear, apart from dark mode.
    /// Where somebody has chosen one, it draws the app's icon that way.
    private static var macStylesIcons: Bool {
        let style = UserDefaults.standard.string(forKey: "AppleIconAppearanceTheme")
        return style != nil && style != "RegularLight"
    }

    private static var observers: [NSObjectProtocol] = []

    /// Show the icon, and keep it in step with the Mac.
    static func start() {
        apply()
        let follow: (Notification) -> Void = { _ in if current == .system { apply() } }
        observers = [
            DistributedNotificationCenter.default().addObserver(
                forName: .init("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main, using: follow
            ),
            // Nothing announces a new icon style, but it is chosen in another app.
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: follow
            ),
        ]
    }

    /// The tile alone, out to the edges.
    var picture: NSImage? {
        Bundle.module.url(forResource: "icon-\(shown.rawValue)", withExtension: "png").flatMap(NSImage.init(contentsOf:))
    }

    /// Put it in the Dock. Where the app's own icon will do it is left alone, so
    /// that macOS can style it and people can change it in Finder. One run from a
    /// build folder has none of its own.
    static func apply() {
        let usesOwn = Bundle.main.bundleIdentifier != nil && current == .system && (macStylesIcons || !macIsDark)
        NSApp.applicationIconImage = usesOwn ? nil : current.dockImage
    }

    /// With the margin and shadow that macOS gives an icon.
    private var dockImage: NSImage? {
        guard let picture else { return nil }
        return NSImage(size: NSSize(width: 512, height: 512), flipped: false) { _ in
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.3)
            shadow.shadowBlurRadius = 10
            shadow.shadowOffset = NSSize(width: 0, height: -5)
            // It would show through glass.
            if self != .glass { shadow.set() }
            picture.draw(in: NSRect(x: 50, y: 50, width: 412, height: 412))
            return true
        }
    }
}
