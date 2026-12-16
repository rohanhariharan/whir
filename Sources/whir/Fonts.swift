import AppKit
import CoreText

/// The terminal's typeface. We ship a Nerd Font so prompts and TUIs that draw
/// glyphs from the private-use area — powerline arrows, git branches, folder
/// icons — render instead of showing boxes.
enum Fonts {
    private static var registered = false

    static func register() {
        guard !registered else { return }
        registered = true
        let names = ["FiraCodeNerdFontMono-Regular", "FiraCodeNerdFontMono-Bold"]
        for name in names {
            guard let url = Bundle.module.url(forResource: name, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// PostScript names vary between Nerd Font releases, so find one that
    /// matches rather than hard-coding it.
    private static let regularName: String? = {
        let all = NSFontManager.shared.availableFonts
        if let exact = all.first(where: { $0 == "FiraCodeNFM-Reg" }) { return exact }
        return all.first { $0.contains("FiraCode") && $0.contains("NF") && $0.contains("Reg") }
            ?? all.first { $0.contains("FiraCodeNerdFontMono") && $0.contains("Regular") }
    }()

    private static let boldName: String? = {
        let all = NSFontManager.shared.availableFonts
        if let exact = all.first(where: { $0 == "FiraCodeNFM-Bold" }) { return exact }
        return all.first { $0.contains("FiraCode") && $0.contains("NF") && $0.contains("Bold") }
            ?? all.first { $0.contains("FiraCodeNerdFontMono") && $0.contains("Bold") }
    }()

    static func mono(size: CGFloat, bold: Bool = false) -> NSFont {
        register()
        let name = bold ? boldName : regularName
        if let name, let font = NSFont(name: name, size: size) { return font }
        return NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .semibold : .regular)
    }
}
