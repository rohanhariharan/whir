import AppKit

/// What the tab wears: a real icon where one exists, a symbol where it doesn't.
///
/// Order matters — a user-supplied image beats an installed app, which beats a
/// generic symbol, because the first two are actually about the program.
enum ProgramIcon {
    private static var cache: [String: NSImage] = [:]

    static func image(for program: String?, size: CGFloat, color: NSColor) -> NSImage? {
        // The tint is part of the key: the same symbol is drawn selected,
        // unselected and in both appearances.
        let rgb = color.usingColorSpace(.sRGB) ?? color
        let key = "\(program ?? "-")@\(Int(size))#\(rgb.redComponent),\(rgb.greenComponent),\(rgb.alphaComponent)"
        if let cached = cache[key] { return cached }
        if cache.count > 128 { cache.removeAll(keepingCapacity: true) }

        let image = resolve(program: program, size: size, color: color)
        if let image { cache[key] = image }
        return image
    }

    private static func resolve(program: String?, size: CGFloat, color: NSColor) -> NSImage? {
        guard let program, !program.isEmpty else {
            return symbolImage("terminal", size: size, color: color)
        }

        if program == "project" { return symbolImage("arrow.triangle.branch", size: size, color: color) }
        if program == "document" { return symbolImage("doc.text", size: size, color: color) }
        if program == "browser" { return symbolImage("globe", size: size, color: color) }
        if let custom = userIcon(for: program) { return custom }

        // A shell has no app of its own, so it wears Terminal's.
        if isShell(program), let terminal = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.apple.Terminal"
        ) {
            return NSWorkspace.shared.icon(forFile: terminal.path)
        }

        if let app = application(matching: program) {
            return NSWorkspace.shared.icon(forFile: app.path)
        }
        return symbolImage(symbol(for: program), size: size, color: color)
    }

    /// Drop `~/Library/Application Support/whir/icons/<program>.png` in and that
    /// program gets that icon. This is the honest answer for tools with no app
    /// bundle, like most agent CLIs.
    private static func userIcon(for program: String) -> NSImage? {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("whir/icons", isDirectory: true)
        for ext in ["png", "icns", "tiff"] {
            let url = base.appendingPathComponent("\(program).\(ext)")
            if let image = NSImage(contentsOf: url) { return image }
        }
        return nil
    }

    /// `opencode` finds `OpenCode.app`; `claude` finds nothing if it isn't
    /// installed, and falls through to the symbol.
    private static func application(matching program: String) -> URL? {
        let target = program.lowercased().replacingOccurrences(of: " ", with: "")
        guard target.count >= 4 else { return nil }

        let roots = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Applications"),
        ]

        for root in roots {
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil
            ) else { continue }

            for item in items where item.pathExtension == "app" {
                let name = item.deletingPathExtension().lastPathComponent
                    .lowercased().replacingOccurrences(of: " ", with: "")
                if name == target { return item }
            }
            for item in items where item.pathExtension == "app" {
                let name = item.deletingPathExtension().lastPathComponent
                    .lowercased().replacingOccurrences(of: " ", with: "")
                if name.hasPrefix(target) || name.hasSuffix(target) { return item }
            }
        }
        return nil
    }

    static func symbolImage(_ name: String, size: CGFloat, color: NSColor) -> NSImage? {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            return nil
        }
        let scale = NSImage.SymbolConfiguration(pointSize: size - 2, weight: .regular)
        let tint = NSImage.SymbolConfiguration(paletteColors: [color])
        return image.withSymbolConfiguration(scale.applying(tint))
    }

    private static func isShell(_ program: String) -> Bool {
        ["zsh", "bash", "fish", "sh", "dash", "nu", "ksh", "tcsh"]
            .contains(program.lowercased())
    }

    static func symbol(for program: String?) -> String {
        guard let name = program?.lowercased(), !name.isEmpty else { return "terminal" }

        switch name {
        case "vim", "nvim", "vi", "emacs", "hx", "helix": return "pencil.line"
        case "htop", "top", "btop", "nvtop": return "chart.bar.xaxis"
        case "opencode", "oc": return "sparkles"
        case "claude", "claude-code": return "brain"
        case "codex": return "quote.bubble"
        case "git", "lazygit", "tig": return "arrow.triangle.branch"
        case "ssh", "mosh", "tailscale": return "network"
        case "docker", "podman", "kubectl": return "shippingbox"
        case "diff", "vimdiff": return "arrow.left.arrow.right"
        case "python", "python3", "node", "bun", "deno", "ruby", "go", "cargo", "rustc":
            return "chevron.left.forwardslash.chevron.right"
        case "nano", "pico", "micro": return "doc.text"
        case "less", "more", "bat": return "doc.plaintext"
        case "npm", "pnpm", "yarn": return "shippingbox"
        case "man": return "book"
        case "zsh", "bash", "fish", "sh", "dash", "nu": return "apple.terminal"
        default: return "terminal"
        }
    }
}
