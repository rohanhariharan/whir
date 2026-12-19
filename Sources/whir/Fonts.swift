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

    /// The terminal's font: the one chosen in Settings, or ours.
    static func terminal(size: CGFloat, bold: Bool = false) -> NSFont {
        mono(family: Preferences.textFamily, size: size, bold: bold)
    }

    static func mono(family: String? = nil, size: CGFloat, bold: Bool = false) -> NSFont {
        register()
        let ours = (bold ? boldName : regularName).flatMap { NSFont(name: $0, size: size) }
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .semibold : .regular)
        guard let family else { return ours }
        let chosen = family == systemFamily
            ? NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .semibold : .regular)
            // A font that has since been removed falls back to ours.
            : NSFontManager.shared.font(withFamily: family, traits: bold ? .boldFontMask : [], weight: bold ? 9 : 5, size: size)
                ?? (bold ? NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) : nil)
        guard let chosen else { return ours }
        // Prompts draw icons that few fonts have. Ours has them.
        let descriptor = chosen.fontDescriptor.addingAttributes([.cascadeList: [ours.fontDescriptor]])
        return NSFont(descriptor: descriptor, size: size) ?? chosen
    }

    /// The same font with every character drawn on its own.
    static func withoutLigatures(_ font: NSFont) -> NSFont {
        let off = [
            (kContextualAlternatesType, kContextualAlternatesOffSelector),
            (kLigaturesType, kCommonLigaturesOffSelector),
        ].map { [NSFontDescriptor.FeatureKey.typeIdentifier: $0.0, .selectorIdentifier: $0.1] }
        return NSFont(descriptor: font.fontDescriptor.addingAttributes([.featureSettings: off]), size: font.pointSize) ?? font
    }

    /// Apple's own, which has no family name that can be looked up.
    static let systemFamily = "SF Mono"

    /// Fixed-width families on this Mac, besides the one Whir comes with.
    static let families: [String] = {
        register()
        let ours = regularName.flatMap { NSFont(name: $0, size: 12)?.familyName }
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        var found = Set([systemFamily])
        for name in names where !name.hasPrefix(".") {
            // A family can have one fixed-width member and still be drawn with
            // another, so ask for the one that would be used.
            guard let family = NSFont(name: name, size: 12)?.familyName, !family.hasPrefix("."),
                  family != ours, !found.contains(family),
                  let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: 12),
                  isForText(font) else { continue }
            found.insert(family)
        }
        return found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }()

    /// Symbol and emoji fonts count as fixed width too, but have no letters.
    private static func isForText(_ font: NSFont) -> Bool {
        let characters = Array("Mi0$".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        guard CTFontGetGlyphsForCharacters(font as CTFont, characters, &glyphs, characters.count) else { return false }
        var advances = [CGSize](repeating: .zero, count: glyphs.count)
        CTFontGetAdvancesForGlyphs(font as CTFont, .horizontal, glyphs, &advances, glyphs.count)
        return advances.allSatisfy { abs($0.width - advances[0].width) < 0.01 }
    }

    /// How tall a line of text is, before it is snapped to pixels.
    static func lineHeight(_ font: NSFont, spacing: Double = Preferences.lineSpacing) -> CGFloat {
        let font = font as CTFont
        let natural = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        return ceil(natural * spacing)
    }
}
