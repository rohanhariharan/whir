import AppKit
import UniformTypeIdentifiers

extension ColorScheme {
    /// Page, text, cursor, selection, then the 16 named colours.
    init(id: String, name: String, dark: String, light: String) {
        self.init(id: id, name: name, dark: Variant(dark)!, light: Variant(light)!)
    }

    /// From iTerm2-Color-Schemes, MIT; see App/Licenses.
    static let more: [ColorScheme] = [
        ColorScheme(
            id: "dracula", name: "Dracula",
            dark: "282a36 f8f8f2 f8f8f2 44475a 21222c ff5555 50fa7b f1fa8c bd93f9 ff79c6 8be9fd f8f8f2 6272a4 ff6e6e 69ff94 ffffa5 d6acff ff92df a4ffff ffffff",
            // Alucard, its own light version.
            light: "fffbeb 1f1f1f 1f1f1f cfcfde 1f1f1f cb3a2a 14710a 846e15 644ac9 a3144d 036a96 6c664b 6c664b cb3a2a 14710a 846e15 644ac9 a3144d 036a96 1f1f1f"
        ),
        ColorScheme(
            id: "nord", name: "Nord",
            dark: "2e3440 d8dee9 eceff4 eceff4 3b4252 bf616a a3be8c ebcb8b 81a1c1 b48ead 88c0d0 e5e9f0 596377 bf616a a3be8c ebcb8b 81a1c1 b48ead 8fbcbb eceff4",
            light: "e5e9f0 414858 7bb3c3 d8dee9 3b4252 bf616a 96b17f c5a565 81a1c1 b48ead 7bb3c3 a5abb6 4c566a bf616a 96b17f c5a565 81a1c1 b48ead 82afae eceff4"
        ),
        ColorScheme(
            id: "night-owl", name: "Night Owl",
            dark: "011627 d6deeb 7e57c2 5f7e97 011627 ef5350 22da6e addb67 82aaff c792ea 21c7a8 ffffff 575656 ef5350 22da6e ffeb95 82aaff c792ea 7fdbca ffffff",
            light: "fbfbfb 403f53 403f53 e0e0e0 403f53 de3d3b 08916a e0af02 288ed7 d6438a 2aa298 bdbdbd 989fb1 de3d3b 08916a daaa01 288ed7 d6438a 2aa298 f0f0f0"
        ),
        ColorScheme(
            id: "monokai-pro", name: "Monokai Pro",
            dark: "2d2a2e fcfcfa c1c0c0 5b595c 2d2a2e ff6188 a9dc76 ffd866 fc9867 ab9df2 78dce8 fcfcfa 727072 ff6188 a9dc76 ffd866 fc9867 ab9df2 78dce8 fcfcfa",
            light: "faf4f2 29242a 706b6e bfb9ba faf4f2 e14775 269d69 cc7a0a e16032 7058be 1c8ca8 29242a a59fa0 e14775 269d69 cc7a0a e16032 7058be 1c8ca8 29242a"
        ),
        ColorScheme(
            id: "material", name: "Material",
            dark: "0f111a 8f93a2 ffcc00 1f2233 546e7a ff5370 c3e88d ffcb6b 82aaff c792ea 89ddff ffffff 546e7a ff5370 c3e88d ffcb6b 82aaff c792ea 89ddff ffffff",
            light: "eaeaea 232322 16afca c2c2c2 212121 b7141f 457b24 f6981e 134eb2 560088 0e717c afafaf 424242 e83b3f 7aba3a bfaa00 54a4f3 aa4dbc 26bbd1 d9d9d9"
        ),
        ColorScheme(
            id: "nightfox", name: "Nightfox",
            dark: "192330 cdcecf cdcecf 2b3b51 393b44 c94f6d 81b29a dbc074 719cd6 9d79d6 63cdcf dfdfe0 575860 d16983 8ebaa4 e0c989 86abdc baa1e2 7ad5d6 e4e4e5",
            light: "f6f2ee 3d2b5a 3d2b5a e7d2be 352c24 a5222f 396847 ac5402 2848a9 6e33ce 287980 bfb6ae 534c45 b3434e 577f63 b86e28 4863b6 8452d5 488d93 f4ece6"
        ),
        ColorScheme(
            id: "horizon", name: "Horizon",
            dark: "1c1e26 d5d8da 6c6f93 6c6f93 000000 e95678 29d398 fab795 26bbd9 ee64ac 59e1e3 e5e5e5 666666 ec6a88 3fdaa4 fbc3a7 3fc4de f075b5 6be4e6 e5e5e5",
            light: "fdf0ed 16161d d3a89d f9cec3 16161d fc4777 00ca86 f2a682 00bedd ff58b1 00cdcb bfafac 1a1c24 fe5f87 00d193 e5a688 00c9e2 ff6cba 00c3c2 fff2ef"
        ),
        ColorScheme(
            id: "iceberg", name: "Iceberg",
            dark: "161821 c6c8d1 c6c8d1 c6c8d1 1e2132 e27878 b4be82 e2a478 84a0c6 a093c7 89b8c2 c6c8d1 6b7089 e98989 c0ca8e e9b189 91acd1 ada0d3 95c4ce d2d4de",
            light: "e8e9ec 33374c 33374c 33374c dcdfe7 cc517a 668e3d c57339 2d539e 7759b4 3f83a6 33374c 8389a3 cc3768 598030 b6662d 22478e 6845ad 327698 262a3f"
        ),
        ColorScheme(
            id: "melange", name: "Melange",
            dark: "292522 ece1d7 ece1d7 ece1d7 34302c bd8183 78997a e49b5d 7f91b2 b380b0 7b9695 c1a78e 867462 d47766 85b695 ebc06d a3a9ce cf9bc2 89b3b6 ece1d7",
            light: "f1f1f1 54433a 54433a 54433a e9e1db c77b8b 6e9b72 bc5c00 7892bd be79bb 739797 7d6658 a98a78 bf0021 3a684a a06d00 465aa4 904180 3d6568 54433a"
        ),
        ColorScheme(
            id: "selenized", name: "Selenized",
            dark: "103c48 adbcbc adbcbc 184956 184956 fa5750 75b938 dbb32d 4695f7 f275be 41c7b9 adbcbc 72898f ff665c 84c747 ebc13d 58a3ff ff84cd 53d6c7 cad8d9",
            light: "fbf3db 53676d 53676d ece3cc ece3cc d2212d 489100 ad8900 0072d4 ca4898 009c8f 53676d 909995 cc1729 428b00 a78300 006dce c44392 00978a 3a4d53"
        ),
        ColorScheme(
            id: "xcode", name: "Xcode",
            dark: "292a30 dfdfe0 dfdfe0 414453 414453 ff8170 78c2b3 d9c97c 4eb0cc ff7ab2 b281eb dfdfe0 7f8c98 ff8170 acf2e4 ffa14f 6bdfff ff7ab2 dabaff dfdfe0",
            light: "ffffff 262626 262626 b4d8fd b4d8fd d12f1b 3e8087 78492a 0f68a0 ad3da4 804fb8 262626 8a99a6 d12f1b 23575c 78492a 0b4f79 ad3da4 4b21b0 262626"
        ),
        ColorScheme(
            id: "modus", name: "Modus",
            dark: "000000 ffffff ffffff 5a5a5a 000000 ff5f59 44bc44 d0bc00 2fafff feacd0 00d3d0 a6a6a6 595959 ff7f9f 00c06f fec43f 79a8ff b6a0ff 6ae4b9 ffffff",
            light: "ffffff 000000 000000 bdbdbd 000000 a60000 006800 6f5500 0031a9 721045 005e8b a6a6a6 595959 972500 00663f 884900 3548cf 531ab6 005f5f 595959"
        ),
        ColorScheme(
            id: "tomorrow", name: "Tomorrow",
            dark: "1d1f21 c5c8c6 c5c8c6 373b41 000000 cc6666 b5bd68 f0c674 81a2be b294bb 8abeb7 ffffff 4c4c4c cc6666 b5bd68 f0c674 81a2be b294bb 8abeb7 ffffff",
            light: "ffffff 4d4d4c 4d4d4c d6d6d6 000000 c82829 718c00 eab700 4271ae 8959a8 3e999f bfbfbf 000000 c82829 718c00 eab700 4271ae 8959a8 3e999f ffffff"
        ),
        ColorScheme(
            id: "poimandres", name: "Poimandres",
            dark: "1a1e28 a6accd ffffff a6accd 1a1e28 d0679d 5de4c7 fffac2 89ddff fcc5e9 add7ff ffffff a6accd d0679d 5de4c7 fffac2 add7ff fae4fc 89ddff ffffff",
            light: "fefeff 969cbd 969cbd 969cbd fefeff ff2090 01dab2 e5ba4e 8abacd eb8394 8abacd 000000 969cbd ff2090 01dab2 e5ba4e 0ebfff eb8394 0ebfff 000000"
        ),
        ColorScheme(
            id: "zenbones", name: "Zenbones",
            dark: "1c1917 b4bdc3 c4cacf 3d4042 1c1917 de6e7c 819b69 b77e64 6099c0 b279a7 66a5ad b4bdc3 4d4540 e8838f 8bae68 d68c67 61abda cf86c1 65b8c1 888f94",
            light: "f0edec 2c363c 2c363c cbd9e3 f0edec a8334c 4f6c31 944927 286486 88507d 3b8992 2c363c b5a7a0 94253e 3f5a22 803d1c 1d5573 7b3b70 2b747c 4f5e68"
        ),
    ]
}

extension ColorScheme.Variant {
    init?(_ words: String) {
        let values = words.split(separator: " ").compactMap { UInt32($0, radix: 16) }
        guard values.count == 20 else { return nil }
        self.init(pane: values[0], ink: values[1], cursor: values[2], selection: values[3], named: Array(values[4...]))
        // Some swap the text's colour where it is selected. Whir keeps it, so
        // the two must differ.
        if abs(Self.brightness(selection) - Self.brightness(ink)) < 0.25 { selection = Palette.mix(pane, ink, 0.22) }
    }

    static func brightness(_ v: UInt32) -> Double {
        (0.2126 * Double((v >> 16) & 0xff) + 0.7152 * Double((v >> 8) & 0xff) + 0.0722 * Double(v & 0xff)) / 255
    }

    var isDark: Bool { Self.brightness(pane) < Self.brightness(ink) }
}

/// Themes you add: files in a folder of their own, as Ghostty or iTerm2 has
/// them. A file holds one look, so it is the dark or the light half of a theme,
/// and two called "Name Dark" and "Name Light" make one whole.
enum ThemeFiles {
    static var folder: URL {
        URL(fileURLWithPath: Control.serverPath).deletingLastPathComponent().appendingPathComponent("themes", isDirectory: true)
    }

    struct Problem: LocalizedError {
        var errorDescription: String?
    }

    private static func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func load() -> [ColorScheme] {
        var found: [ColorScheme] = []
        for file in files() {
            guard let variant = try? read(file) else { continue }
            let name = whole(file)
            let id = "file:" + name
            if let index = found.firstIndex(where: { $0.id == id }) {
                if variant.isDark { found[index].dark = variant } else { found[index].light = variant }
            } else {
                // The other half is Whir's own until there is one.
                found.append(ColorScheme(
                    id: id, name: name, dark: variant.isDark ? variant : ColorScheme.whir.dark, light: variant.isDark ? ColorScheme.whir.light : variant
                ))
            }
        }
        return found
    }

    /// "Iceberg" for "Iceberg Dark.itermcolors".
    private static func whole(_ file: URL) -> String {
        let name = file.pathExtension.isEmpty || !["itermcolors", "conf", "theme", "txt"].contains(file.pathExtension.lowercased())
            ? file.lastPathComponent : file.deletingPathExtension().lastPathComponent
        let half = name.replacing(#/[ _-]+(dark|light)$/#.ignoresCase(), with: "")
        return half.isEmpty ? name : half
    }

    static func isAdded(_ scheme: ColorScheme) -> Bool { scheme.id.hasPrefix("file:") }

    /// Copy a file in, and say which theme it became.
    static func add(_ file: URL) throws -> String {
        _ = try read(file)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let place = folder.appendingPathComponent(file.lastPathComponent)
        if place.standardizedFileURL != file.standardizedFileURL {
            let data = try Data(contentsOf: file)
            try data.write(to: place, options: .atomic)
        }
        ColorScheme.reload()
        return "file:" + whole(file)
    }

    static func remove(_ scheme: ColorScheme) {
        for file in files() where "file:" + whole(file) == scheme.id { try? FileManager.default.trashItem(at: file, resultingItemURL: nil) }
        ColorScheme.reload()
    }

    static func read(_ file: URL) throws -> ColorScheme.Variant {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? .max
        guard size < 256 * 1024, let data = try? Data(contentsOf: file) else { throw Problem(errorDescription: "That file is too big to be a theme, or can’t be read.") }
        let colors: [String: UInt32]
        if let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            colors = iterm(list)
        } else {
            colors = ghostty(String(decoding: data, as: UTF8.self))
        }
        guard let pane = colors["background"], let ink = colors["foreground"], (0..<16).allSatisfy({ colors["\($0)"] != nil }) else {
            throw Problem(errorDescription: "It needs a background, a foreground and 16 colours, written as Ghostty or iTerm2 does.")
        }
        let words = [pane, ink, colors["cursor"] ?? ink, colors["selection"] ?? ink] + (0..<16).map { colors["\($0)"]! }
        return ColorScheme.Variant(words.map { String($0, radix: 16) }.joined(separator: " "))!
    }

    private static func ghostty(_ text: String) -> [String: UInt32] {
        let names = ["background": "background", "foreground": "foreground", "cursor-color": "cursor", "selection-background": "selection"]
        var colors: [String: UInt32] = [:]
        func value(_ word: String) -> UInt32? {
            let hex = word.hasPrefix("#") ? String(word.dropFirst()) : word
            return hex.count == 6 ? UInt32(hex, radix: 16) : nil
        }
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 3, parts[0] == "palette", let index = Int(parts[1]) { colors["\(index)"] = value(parts[2]) }
            else if parts.count == 2, let name = names[parts[0]] { colors[name] = value(parts[1]) }
        }
        return colors
    }

    private static func iterm(_ list: [String: Any]) -> [String: UInt32] {
        var colors: [String: UInt32] = [:]
        func take(_ key: String, _ name: String) {
            guard let parts = list[key] as? [String: Any] else { return }
            let channels = ["Red", "Green", "Blue"].compactMap { (parts["\($0) Component"] as? NSNumber)?.doubleValue }
            guard channels.count == 3, channels.allSatisfy(\.isFinite) else { return }
            colors[name] = channels.reduce(0) { $0 << 8 | UInt32((min(max($1, 0), 1) * 255).rounded()) }
        }
        for index in 0..<16 { take("Ansi \(index) Color", "\(index)") }
        for (key, name) in ["Background Color": "background", "Foreground Color": "foreground", "Cursor Color": "cursor", "Selection Color": "selection"] { take(key, name) }
        return colors
    }
}
