import AppKit

enum Palette {
    /// The 16 named colours, tuned to the pane they sit on. The light set is
    /// darker across the board, including its whites, so nothing a program
    /// prints disappears into the page.
    private static let dark: [UInt32] = [
        0x3a3a3e, 0xf0776c, 0x8cc570, 0xe2b866, 0x74a8f5, 0xc490e4, 0x62c3c6, 0xc8c8cc,
        0x74747c, 0xff9388, 0xa6d98c, 0xf2cd83, 0x93bffc, 0xd7abf2, 0x82d8da, 0xf4f4f6,
    ]
    private static let light: [UInt32] = [
        0x2a2a2c, 0xb8372b, 0x3c7a2a, 0x8a6100, 0x2a62b8, 0x8a3fa8, 0x14757a, 0x6b6963,
        0x76746e, 0xc5402f, 0x43802f, 0x8f660a, 0x2f69c4, 0x9448b2, 0x1a7a7f, 0x55534e,
    ]

    /// The xterm 256-colour set: 16 named, a 6×6×6 cube, then 24 greys.
    static func ansi(dark isDark: Bool) -> [UInt32] {
        let steps: [UInt32] = [0, 95, 135, 175, 215, 255]
        let cube = (0..<216).map { n -> UInt32 in
            steps[n / 36] << 16 | steps[(n / 6) % 6] << 8 | steps[n % 6]
        }
        let greys = (0..<24).map { UInt32(8 + $0 * 10) * 0x010101 }
        return (isDark ? dark : light) + cube + greys
    }

    static func hex(_ v: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((v >> 16) & 0xff) / 255,
            green: CGFloat((v >> 8) & 0xff) / 255,
            blue: CGFloat(v & 0xff) / 255,
            alpha: 1
        )
    }
}

/// Colours and metrics for the app chrome and the terminal surface.
struct Theme {
    var isDark: Bool

    /// The frame recedes and the panes sit a step above it. Regions are told
    /// apart by surface colour alone, so nothing needs a divider.
    var chrome: NSColor { pick(0x141415, 0xefede8) }
    var pane: NSColor { pick(0x1c1c1e, 0xfdfcfa) }
    var hover: NSColor { pick(0x202022, 0xe6e4de) }
    var selected: NSColor { pick(0x2b2b2e, 0xdbd8d0) }

    var ink: NSColor { pick(0xe8e8ea, 0x1d1d1f) }
    var secondary: NSColor { pick(0xa0a0a6, 0x5f5d58) }
    var tertiary: NSColor { pick(0x7c7c83, 0x77756e) }
    var cursor: NSColor { pick(0x6aa8ff, 0x2f6bb0) }

    var selection: NSColor { pick(0x34507d, 0xbfd5f3) }
    var match: NSColor { pick(0x5b4a1e, 0xf7e4ae) }
    var currentMatch: NSColor { pick(0xf0b34f, 0xf2b23c) }

    /// Agent states. Each also has its own shape, so colour is never the only
    /// thing telling them apart.
    var waiting: NSColor { pick(0xf0b34f, 0xa86400) }
    var finished: NSColor { pick(0x86c96f, 0x3c7a2a) }
    var failed: NSColor { pick(0xf0776c, 0xb8372b) }

    /// The edge on the panel that has the keyboard, once there is a choice.
    var focusRing: NSColor { cursor.withAlphaComponent(isDark ? 0.55 : 0.5) }

    static let fontSize: CGFloat = 13
    var font: NSFont { Fonts.mono(size: Self.fontSize) }

    private func pick(_ dark: UInt32, _ light: UInt32) -> NSColor {
        Palette.hex(isDark ? dark : light)
    }

    static var current: Theme {
        Theme(isDark: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    }
}
