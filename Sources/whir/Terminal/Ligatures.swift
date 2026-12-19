import CoreText
import Foundation

/// Finds symbols a font draws joined, such as => and !=.
///
/// Each cell still gets a picture of its own, holding the part of the ligature
/// that falls in it, so any length works and cells keep their own backgrounds.
final class Ligatures {
    /// A glyph that reaches into a cell, and how many cells away it starts.
    struct Piece: Hashable {
        var glyph: CGGlyph
        var offset: Int
    }

    struct Part {
        var pieces: [Piece]
        var isFirst: Bool
        var isLast: Bool
        /// The columns of the whole ligature, counted from where the symbols start.
        var range: Range<Int>
    }

    private struct Symbols: Hashable {
        var text: [UInt8]
        var bold: Bool
        var italic: Bool
    }

    /// How wide the font makes a character, before cells are snapped to pixels.
    let advance: CGFloat
    private let regular: CTFont
    private let bold: CTFont
    private var known: [Symbols: [Part?]] = [:]

    init(regular: CTFont, bold: CTFont) {
        self.regular = regular
        self.bold = bold
        var glyph = CGGlyph(), character: UniChar = 0x4d, size = CGSize.zero
        CTFontGetGlyphsForCharacters(regular, &character, &glyph, 1)
        CTFontGetAdvancesForGlyphs(regular, .horizontal, &glyph, &size, 1)
        advance = max(size.width, 1)
    }

    /// What to draw in place of the usual characters, by column.
    func parts(in snapshot: GridSnapshot, row: Int) -> [Int: Part] {
        var found: [Int: Part] = [:]
        let cursor = snapshot.cursorVisible && snapshot.cursorY == row ? snapshot.cursorX : nil
        var column = 0
        while column < snapshot.cols {
            let start = column, first = snapshot[start, row]
            column += 1
            guard Self.isSymbol(first.codepoint) else { continue }
            while column < snapshot.cols {
                let next = snapshot[column, row]
                guard Self.isSymbol(next.codepoint), Self.looksAlike(first, next) else { break }
                column += 1
            }
            guard column - start > 1 else { continue }
            if !snapshot.clusters.isEmpty, (start..<column).contains(where: { snapshot.cluster($0, row) != nil }) { continue }

            let text = (start..<column).map { UInt8(snapshot[$0, row].codepoint) }
            for (index, part) in shape(Symbols(text: text, bold: first.bold, italic: first.italic)).enumerated() {
                guard let part else { continue }
                // Under the cursor the characters come apart, to be edited.
                if let cursor, part.range.contains(cursor - start) { continue }
                found[start + index] = part
            }
        }
        return found
    }

    /// Only punctuation is joined. Letters never are, and leaving them out
    /// keeps the number of different things to look up small.
    private static func isSymbol(_ codepoint: UInt32) -> Bool {
        switch codepoint {
        case 33...47, 58...64, 91...96, 123...126: return true
        default: return false
        }
    }

    /// A change of colour usually means a change of meaning: the + beside an
    /// added line isn't part of the line.
    private static func looksAlike(_ a: GridCell, _ b: GridCell) -> Bool {
        a.bold == b.bold && a.italic == b.italic && a.faint == b.faint && a.inverse == b.inverse
            && a.fg == b.fg && a.bg == b.bg
    }

    private func shape(_ symbols: Symbols) -> [Part?] {
        if let parts = known[symbols] { return parts }
        if known.count > 4096 { known.removeAll(keepingCapacity: true) }
        let parts = makeParts(symbols)
        known[symbols] = parts
        return parts
    }

    private func makeParts(_ symbols: Symbols) -> [Part?] {
        let font = symbols.bold ? bold : regular
        let count = symbols.text.count
        let none = [Part?](repeating: nil, count: count)

        var characters = symbols.text.map(UniChar.init)
        var plain = [CGGlyph](repeating: 0, count: count)
        guard CTFontGetGlyphsForCharacters(font, &characters, &plain, count) else { return none }

        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: String(decoding: symbols.text, as: UTF8.self),
            attributes: [.init(kCTFontAttributeName as String): font]
        ))
        var placed: [(glyph: CGGlyph, column: Int)] = []
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let length = CTRunGetGlyphCount(run), all = CFRange(location: 0, length: 0)
            var glyphs = [CGGlyph](repeating: 0, count: length)
            var positions = [CGPoint](repeating: .zero, count: length)
            CTRunGetGlyphs(run, all, &glyphs)
            CTRunGetPositions(run, all, &positions)
            for (glyph, position) in zip(glyphs, positions) {
                placed.append((glyph, Int((position.x / advance).rounded())))
            }
        }
        // A font that squeezes several characters into fewer cells would leave
        // the rest of the line out of step with the grid.
        guard abs(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - CGFloat(count) * advance) < advance / 2,
              placed.allSatisfy({ (0..<count).contains($0.column) }) else { return none }

        var changed = [Bool](repeating: true, count: count)
        for (glyph, column) in placed where glyph == plain[column] { changed[column] = false }
        guard changed.contains(true) else { return none }

        var parts = none
        var start = 0
        while start < count {
            guard changed[start] else { start += 1; continue }
            let end = changed[start...].firstIndex(of: false) ?? count
            let glyphs = placed.filter { (start..<end).contains($0.column) }.map { item in
                var glyph = item.glyph
                var box = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, nil, 1)
                if symbols.italic { box = box.applying(GlyphAtlas.slant) }
                return (glyph: glyph, column: item.column, box: box)
            }
            for column in start..<end {
                let pieces = glyphs.compactMap { item -> Piece? in
                    let left = CGFloat(item.column - column) * advance + item.box.minX
                    guard !item.box.isEmpty, left < advance + 1, left + item.box.width > -1 else { return nil }
                    return Piece(glyph: item.glyph, offset: item.column - column)
                }
                parts[column] = Part(
                    pieces: pieces, isFirst: column == start, isLast: column == end - 1, range: start..<end
                )
            }
            start = end
        }
        return parts
    }
}
