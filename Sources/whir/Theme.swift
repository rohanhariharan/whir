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

    /// Whir's own named colours, for its own theme.
    static func whir(dark isDark: Bool) -> [UInt32] { isDark ? dark : light }

    /// The xterm 256-colour set: 16 named, a 6×6×6 cube, then 24 greys, with
    /// the named ones from the theme chosen.
    static func ansi(dark isDark: Bool) -> [UInt32] {
        ansi(named: Theme(isDark: isDark).named)
    }

    static func ansi(named: [UInt32]) -> [UInt32] {
        let steps: [UInt32] = [0, 95, 135, 175, 215, 255]
        let cube = (0..<216).map { n -> UInt32 in
            steps[n / 36] << 16 | steps[(n / 6) % 6] << 8 | steps[n % 6]
        }
        let greys = (0..<24).map { UInt32(8 + $0 * 10) * 0x010101 }
        return named + cube + greys
    }

    /// Part of the way from one colour to another.
    static func mix(_ a: UInt32, _ b: UInt32, _ t: CGFloat) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let x = CGFloat((a >> shift) & 0xff), y = CGFloat((b >> shift) & 0xff)
            return UInt32((x + (y - x) * t).rounded()) << shift
        }
        return channel(16) | channel(8) | channel(0)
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
    var scheme: ColorScheme = .chosen

    private var variant: ColorScheme.Variant { isDark ? scheme.dark : scheme.light }
    /// Whir's own colours are set by hand; any other theme's frame is worked
    /// out from its page, text and named colours.
    private var isWhir: Bool { scheme.id == ColorScheme.whir.id }

    /// The 16 named colours a program prints in.
    var named: [UInt32] { variant.named }

    /// The frame recedes and the panes sit a step above it. Regions are told
    /// apart by surface colour alone, so nothing needs a divider.
    var chrome: NSColor { own(0x141415, 0xefede8) { Palette.mix($0.pane, 0, isDark ? 0.32 : 0.06) } }
    var pane: NSColor { Palette.hex(variant.pane) }
    var hover: NSColor { own(0x202022, 0xe6e4de) { Palette.mix(chromeValue, $0.ink, isDark ? 0.05 : 0.06) } }
    var selected: NSColor { own(0x2b2b2e, 0xdbd8d0) { Palette.mix(chromeValue, $0.ink, isDark ? 0.11 : 0.12) } }

    /// The same two over glass, which shows through them.
    var hoverGlass: NSColor { ink.withAlphaComponent(isDark ? 0.07 : 0.055) }
    var pressedGlass: NSColor { ink.withAlphaComponent(isDark ? 0.13 : 0.11) }

    var ink: NSColor { Palette.hex(variant.ink) }
    var secondary: NSColor { own(0xa0a0a6, 0x5f5d58) { Palette.mix($0.pane, $0.ink, 0.7) } }
    var tertiary: NSColor { own(0x7c7c83, 0x77756e) { Palette.mix($0.pane, $0.ink, 0.52) } }
    var cursor: NSColor { Palette.hex(variant.cursor) }

    var selection: NSColor { Palette.hex(variant.selection) }
    var match: NSColor { own(0x5b4a1e, 0xf7e4ae) { Palette.mix($0.pane, $0.named[3], 0.32) } }
    var currentMatch: NSColor { own(0xf0b34f, 0xf2b23c) { $0.named[11] } }

    /// Agent states. Each also has its own shape, so colour is never the only
    /// thing telling them apart.
    var waiting: NSColor { own(0xf0b34f, 0xa86400) { $0.named[isDark ? 11 : 3] } }
    var finished: NSColor { own(0x86c96f, 0x3c7a2a) { $0.named[isDark ? 10 : 2] } }
    var failed: NSColor { own(0xf0776c, 0xb8372b) { $0.named[isDark ? 9 : 1] } }
    /// A command that ended with exit code 0.
    var worked: NSColor { own(0x5ea8f2, 0x2368c4) { $0.named[isDark ? 12 : 4] } }

    private var chromeValue: UInt32 { Palette.mix(variant.pane, 0, isDark ? 0.32 : 0.06) }

    /// Whir's hand-picked value, or one worked out from another theme.
    private func own(_ dark: UInt32, _ light: UInt32, _ derived: (ColorScheme.Variant) -> UInt32) -> NSColor {
        isWhir ? pick(dark, light) : Palette.hex(derived(variant))
    }

    /// The edge on the panel that has the keyboard, once there is a choice.
    var focusRing: NSColor { cursor.withAlphaComponent(isDark ? 0.55 : 0.5) }

    private func pick(_ dark: UInt32, _ light: UInt32) -> NSColor {
        Palette.hex(isDark ? dark : light)
    }

    static var current: Theme {
        Theme(isDark: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
    }
}

/// A set of colours, in a dark and a light version: which one shows follows
/// Light, Dark or Match Mac.
struct ColorScheme: Equatable {
    struct Variant: Equatable {
        var pane: UInt32
        var ink: UInt32
        var cursor: UInt32
        var selection: UInt32
        /// Black, red, green, yellow, blue, magenta, cyan, white, then the
        /// bright eight.
        var named: [UInt32]
    }

    var id: String
    var name: String
    var dark: Variant
    var light: Variant

    static var chosen: ColorScheme { named(Preferences.colorScheme) }
    static func named(_ id: String) -> ColorScheme { all.first { $0.id == id } ?? whir }

    static let whir = ColorScheme(
        id: "whir", name: "Whir",
        dark: Variant(pane: 0x1c1c1e, ink: 0xe8e8ea, cursor: 0x6aa8ff, selection: 0x34507d, named: Palette.whir(dark: true)),
        light: Variant(pane: 0xfdfcfa, ink: 0x1d1d1f, cursor: 0x2f6bb0, selection: 0xbfd5f3, named: Palette.whir(dark: false))
    )

    /// Whir's, then those you added.
    static private(set) var all = builtIn + ThemeFiles.load()
    static func reload() { all = builtIn + ThemeFiles.load() }

    static let builtIn = [whir] + (classic + more).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

    private static let classic: [ColorScheme] = [
        ColorScheme(
            id: "catppuccin", name: "Catppuccin",
            dark: Variant(pane: 0x1e1e2e, ink: 0xcdd6f4, cursor: 0xf5e0dc, selection: 0x45475a, named: [
                0x45475a, 0xf38ba8, 0xa6e3a1, 0xf9e2af, 0x89b4fa, 0xf5c2e7, 0x94e2d5, 0xbac2de,
                0x585b70, 0xf38ba8, 0xa6e3a1, 0xf9e2af, 0x89b4fa, 0xf5c2e7, 0x94e2d5, 0xa6adc8,
            ]),
            light: Variant(pane: 0xeff1f5, ink: 0x4c4f69, cursor: 0xdc8a78, selection: 0xccd0da, named: [
                0x5c5f77, 0xd20f39, 0x40a02b, 0xdf8e1d, 0x1e66f5, 0xea76cb, 0x179299, 0xacb0be,
                0x6c6f85, 0xd20f39, 0x40a02b, 0xdf8e1d, 0x1e66f5, 0xea76cb, 0x179299, 0xbcc0cc,
            ])
        ),
        ColorScheme(
            id: "tokyo-night", name: "Tokyo Night",
            dark: Variant(pane: 0x1a1b26, ink: 0xc0caf5, cursor: 0xc0caf5, selection: 0x33467c, named: [
                0x15161e, 0xf7768e, 0x9ece6a, 0xe0af68, 0x7aa2f7, 0xbb9af7, 0x7dcfff, 0xa9b1d6,
                0x414868, 0xf7768e, 0x9ece6a, 0xe0af68, 0x7aa2f7, 0xbb9af7, 0x7dcfff, 0xc0caf5,
            ]),
            light: Variant(pane: 0xe1e2e7, ink: 0x3760bf, cursor: 0x3760bf, selection: 0xb7c1e3, named: [
                0xb4b5b9, 0xf52a65, 0x587539, 0x8c6c3e, 0x2e7de9, 0x9854f1, 0x007197, 0x6172b0,
                0xa1a6c5, 0xf52a65, 0x587539, 0x8c6c3e, 0x2e7de9, 0x9854f1, 0x007197, 0x3760bf,
            ])
        ),
        ColorScheme(
            id: "gruvbox", name: "Gruvbox",
            dark: Variant(pane: 0x282828, ink: 0xebdbb2, cursor: 0xebdbb2, selection: 0x504945, named: [
                0x3c3836, 0xcc241d, 0x98971a, 0xd79921, 0x458588, 0xb16286, 0x689d6a, 0xa89984,
                0x928374, 0xfb4934, 0xb8bb26, 0xfabd2f, 0x83a598, 0xd3869b, 0x8ec07c, 0xebdbb2,
            ]),
            light: Variant(pane: 0xfbf1c7, ink: 0x3c3836, cursor: 0x3c3836, selection: 0xd5c4a1, named: [
                0xebdbb2, 0xcc241d, 0x98971a, 0xd79921, 0x458588, 0xb16286, 0x689d6a, 0x7c6f64,
                0x928374, 0x9d0006, 0x79740e, 0xb57614, 0x076678, 0x8f3f71, 0x427b58, 0x3c3836,
            ])
        ),
        ColorScheme(
            id: "rose-pine", name: "Rosé Pine",
            dark: Variant(pane: 0x191724, ink: 0xe0def4, cursor: 0xe0def4, selection: 0x403d52, named: [
                0x26233a, 0xeb6f92, 0x31748f, 0xf6c177, 0x9ccfd8, 0xc4a7e7, 0xebbcba, 0xe0def4,
                0x6e6a86, 0xeb6f92, 0x31748f, 0xf6c177, 0x9ccfd8, 0xc4a7e7, 0xebbcba, 0xe0def4,
            ]),
            light: Variant(pane: 0xfaf4ed, ink: 0x575279, cursor: 0x575279, selection: 0xdfdad9, named: [
                0xf2e9e1, 0xb4637a, 0x286983, 0xea9d34, 0x56949f, 0x907aa9, 0xd7827e, 0x575279,
                0x9893a5, 0xb4637a, 0x286983, 0xea9d34, 0x56949f, 0x907aa9, 0xd7827e, 0x575279,
            ])
        ),
        ColorScheme(
            id: "solarized", name: "Solarized",
            dark: Variant(pane: 0x002b36, ink: 0x93a1a1, cursor: 0x93a1a1, selection: 0x073642, named: [
                0x073642, 0xdc322f, 0x859900, 0xb58900, 0x268bd2, 0xd33682, 0x2aa198, 0xeee8d5,
                0x586e75, 0xcb4b16, 0x859900, 0xb58900, 0x268bd2, 0x6c71c4, 0x2aa198, 0xfdf6e3,
            ]),
            light: Variant(pane: 0xfdf6e3, ink: 0x586e75, cursor: 0x586e75, selection: 0xeee8d5, named: [
                0x073642, 0xdc322f, 0x859900, 0xb58900, 0x268bd2, 0xd33682, 0x2aa198, 0xeee8d5,
                0x657b83, 0xcb4b16, 0x859900, 0xb58900, 0x268bd2, 0x6c71c4, 0x2aa198, 0x93a1a1,
            ])
        ),
        ColorScheme(
            id: "everforest", name: "Everforest",
            dark: Variant(pane: 0x2d353b, ink: 0xd3c6aa, cursor: 0xe69875, selection: 0x475258, named: [
                0x475258, 0xe67e80, 0xa7c080, 0xdbbc7f, 0x7fbbb3, 0xd699b6, 0x83c092, 0xd3c6aa,
                0x7a8478, 0xe67e80, 0xa7c080, 0xdbbc7f, 0x7fbbb3, 0xd699b6, 0x83c092, 0xf2efdf,
            ]),
            light: Variant(pane: 0xfdf6e3, ink: 0x5c6a72, cursor: 0xf57d26, selection: 0xe6e2cc, named: [
                0x5c6a72, 0xf85552, 0x8da101, 0xdfa000, 0x3a94c5, 0xdf69ba, 0x35a77c, 0xa6b0a0,
                0x829181, 0xf85552, 0x8da101, 0xdfa000, 0x3a94c5, 0xdf69ba, 0x35a77c, 0x939f91,
            ])
        ),
        ColorScheme(
            id: "kanagawa", name: "Kanagawa",
            dark: Variant(pane: 0x1f1f28, ink: 0xdcd7ba, cursor: 0xc8c093, selection: 0x2d4f67, named: [
                0x090618, 0xc34043, 0x76946a, 0xc0a36e, 0x7e9cd8, 0x957fb8, 0x6a9589, 0xc8c093,
                0x727169, 0xe82424, 0x98bb6c, 0xe6c384, 0x7fb4ca, 0x938aa9, 0x7aa89f, 0xdcd7ba,
            ]),
            light: Variant(pane: 0xf2ecbc, ink: 0x545464, cursor: 0x43436c, selection: 0xc9cbd1, named: [
                0x1f1f28, 0xc84053, 0x6f894e, 0x77713f, 0x4d699b, 0xb35b79, 0x597b75, 0x545464,
                0x8a8980, 0xd7474b, 0x6e915f, 0x836f4a, 0x6693bf, 0x624c83, 0x5e857a, 0x43436c,
            ])
        ),
        ColorScheme(
            id: "one", name: "One",
            dark: Variant(pane: 0x282c34, ink: 0xabb2bf, cursor: 0x528bff, selection: 0x3e4451, named: [
                0x3f4451, 0xe06c75, 0x98c379, 0xe5c07b, 0x61afef, 0xc678dd, 0x56b6c2, 0xabb2bf,
                0x5c6370, 0xe06c75, 0x98c379, 0xd19a66, 0x61afef, 0xc678dd, 0x56b6c2, 0xd7dae0,
            ]),
            light: Variant(pane: 0xfafafa, ink: 0x383a42, cursor: 0x526fff, selection: 0xe5e5e6, named: [
                0x383a42, 0xe45649, 0x50a14f, 0xc18401, 0x4078f2, 0xa626a4, 0x0184bc, 0xa0a1a7,
                0x696c77, 0xe45649, 0x50a14f, 0x986801, 0x4078f2, 0xa626a4, 0x0184bc, 0x202227,
            ])
        ),
        ColorScheme(
            id: "github", name: "GitHub",
            dark: Variant(pane: 0x0d1117, ink: 0xe6edf3, cursor: 0x2f81f7, selection: 0x264f78, named: [
                0x484f58, 0xff7b72, 0x3fb950, 0xd29922, 0x58a6ff, 0xbc8cff, 0x39c5cf, 0xb1bac4,
                0x6e7681, 0xffa198, 0x56d364, 0xe3b341, 0x79c0ff, 0xd2a8ff, 0x56d4dd, 0xffffff,
            ]),
            light: Variant(pane: 0xffffff, ink: 0x1f2328, cursor: 0x0969da, selection: 0xb6e3ff, named: [
                0x24292f, 0xcf222e, 0x116329, 0x4d2d00, 0x0969da, 0x8250df, 0x1b7c83, 0x6e7781,
                0x57606a, 0xa40e26, 0x1a7f37, 0x633c01, 0x218bff, 0xa475f9, 0x3192aa, 0x8c959f,
            ])
        ),
        ColorScheme(
            id: "ayu", name: "Ayu",
            dark: Variant(pane: 0x1f2430, ink: 0xcccac2, cursor: 0xffcc66, selection: 0x33415e, named: [
                0x171b24, 0xed8274, 0x87d96c, 0xfacc6e, 0x6dcbfa, 0xdabafa, 0x90e1c6, 0xc7c7c7,
                0x686868, 0xf28779, 0xd5ff80, 0xffd173, 0x73d0ff, 0xdfbfff, 0x95e6cb, 0xffffff,
            ]),
            light: Variant(pane: 0xfcfcfc, ink: 0x5c6166, cursor: 0xffaa33, selection: 0xd1e4f4, named: [
                0x000000, 0xea6c6d, 0x6cbf43, 0xeca944, 0x3199e1, 0x9e75c7, 0x46ba94, 0xbababa,
                0x686868, 0xf07171, 0x86b300, 0xf2ae49, 0x399ee6, 0xa37acc, 0x4cbf99, 0xd1d1d1,
            ])
        ),
        ColorScheme(
            id: "flexoki", name: "Flexoki",
            dark: Variant(pane: 0x100f0f, ink: 0xcecdc3, cursor: 0xcecdc3, selection: 0x403e3c, named: [
                0x282726, 0xd14d41, 0x879a39, 0xd0a215, 0x4385be, 0xce5d97, 0x3aa99f, 0x878580,
                0x575653, 0xd14d41, 0x879a39, 0xd0a215, 0x4385be, 0xce5d97, 0x3aa99f, 0xcecdc3,
            ]),
            light: Variant(pane: 0xfffcf0, ink: 0x100f0f, cursor: 0x100f0f, selection: 0xdad8ce, named: [
                0x100f0f, 0xaf3029, 0x66800b, 0xad8301, 0x205ea6, 0xa02f6f, 0x24837b, 0x6f6e69,
                0xb7b5ac, 0xd14d41, 0x879a39, 0xd0a215, 0x4385be, 0xce5d97, 0x3aa99f, 0xcecdc3,
            ])
        ),
    ]
}
