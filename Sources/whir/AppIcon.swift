import AppKit

/// Whir's icon: one blade of the pinwheel in colour, or all of them.
enum AppIcon: String, CaseIterable {
    case standard, inverted

    private static let key = "whir.icon"

    static var current: AppIcon {
        get { UserDefaults.standard.string(forKey: key).flatMap(AppIcon.init) ?? .standard }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            apply()
        }
    }

    /// The tile alone, out to the edges.
    var picture: NSImage? {
        Bundle.module.url(forResource: "icon-\(rawValue)", withExtension: "png").flatMap(NSImage.init(contentsOf:))
    }

    /// Put it in the Dock. The app's own icon needs no help, and leaving it alone
    /// lets macOS tint it and people change it in Finder. One run from a build
    /// folder has none of its own.
    static func apply() {
        NSApp.applicationIconImage = current == .standard && Bundle.main.bundleIdentifier != nil ? nil : current.dockImage
    }

    /// With the margin and shadow that macOS gives an icon.
    private var dockImage: NSImage? {
        guard let picture else { return nil }
        return NSImage(size: NSSize(width: 512, height: 512), flipped: false) { _ in
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.3)
            shadow.shadowBlurRadius = 10
            shadow.shadowOffset = NSSize(width: 0, height: -5)
            shadow.set()
            picture.draw(in: NSRect(x: 50, y: 50, width: 412, height: 412))
            return true
        }
    }
}
