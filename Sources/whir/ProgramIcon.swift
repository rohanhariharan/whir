import AppKit

/// What the tab wears: a real icon where one exists, a symbol where it doesn't.
///
/// Order matters — a user-supplied image beats an installed app, which beats a
/// generic symbol, because the first two are actually about the program.
enum ProgramIcon {
    private static var cache: [String: NSImage] = [:]

    static func image(for program: String?, size: CGFloat, color: NSColor) -> NSImage? {
        // Your own shell looks as it always has; only the others stand out.
        var program = program
        if let shell = program, isShell(shell), shell.lowercased() == Shells.name(of: Shells.preferred).lowercased() { program = nil }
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
        // An idle shell goes by no name.
        guard let program, !program.isEmpty else { return terminal(size: size, color: color) }

        if program == "project" { return symbolImage("arrow.triangle.branch", size: size, color: color) }
        if program == "document" { return symbolImage("doc.text", size: size, color: color) }
        if program == "gbox" { return symbolImage("display", size: size, color: color) }
        if program == "welcome" { return symbolImage("hand.wave", size: size, color: color) }
        if program == "browser" { return symbolImage("globe", size: size, color: color) }
        if let custom = userIcon(for: program) { return custom }

        if isShell(program) { return shellLogo(program) ?? terminal(size: size, color: color) }

        if let app = application(matching: program) {
            return NSWorkspace.shared.icon(forFile: app.path)
        }
        if let logo = logo(of: program) { return logo }
        guard let symbol = symbol(for: program) else { return terminal(size: size, color: color) }
        return symbolImage(symbol, size: size, color: color)
    }

    /// A shell has no app of its own, so it wears Terminal's. So does anything
    /// nothing is known about.
    private static func terminal(size: CGFloat, color: NSColor) -> NSImage? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            return symbolImage("terminal", size: size, color: color)
        }
        return NSWorkspace.shared.icon(forFile: app.path)
    }

    /// The logo of a coding agent, which comes with Jet: most have no app.
    static func logo(of agent: String) -> NSImage? {
        if let known = logos[agent] { return known }
        guard let url = Bundle.module.url(forResource: "agent-\(agent)", withExtension: "svg") else { return nil }
        logos[agent] = NSImage(contentsOf: url)
        return logos[agent]
    }

    private static var logos: [String: NSImage] = [:]

    static func greyLogo(of agent: String) -> NSImage? {
        if let known = logos["grey \(agent)"] { return known }
        guard let logo = logo(of: agent) else { return nil }
        // By hand: blending with grey leaves a tint on most displays.
        let side = 128
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: side * 4, bitsPerPixel: 32
        ), let pixels = bitmap.bitmapData else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        logo.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        for pixel in stride(from: 0, to: side * side * 4, by: 4) {
            let light = 0.3 * Double(pixels[pixel]) + 0.59 * Double(pixels[pixel + 1]) + 0.11 * Double(pixels[pixel + 2])
            for channel in 0..<3 { pixels[pixel + channel] = UInt8(light) }
        }
        let grey = NSImage(size: logo.size)
        grey.addRepresentation(bitmap)
        logos["grey \(agent)"] = grey
        return grey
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
        ["zsh", "bash", "fish", "sh", "dash", "nu", "ksh", "tcsh", "csh", "pwsh", "elvish", "xonsh"]
            .contains(program.lowercased())
    }

    /// A shell that isn't yours wears its own logo, where Jet has one. They
    /// come from each project; NOTICES.md says where and under what licence.
    private static func shellLogo(_ shell: String) -> NSImage? {
        let name = shell.lowercased()
        if let known = logos["shell \(name)"] { return known }
        guard let url = Bundle.module.url(forResource: "shell-\(name)", withExtension: "png") else { return nil }
        logos["shell \(name)"] = NSImage(contentsOf: url)
        return logos["shell \(name)"]
    }

    private static func symbol(for program: String) -> String? {
        switch program.lowercased() {
        case "vim", "nvim", "vi", "emacs", "hx", "helix": return "pencil.line"
        case "htop", "top", "btop", "nvtop": return "chart.bar.xaxis"
        case "opencode", "oc": return "sparkles"
        case "claude", "claude-code": return "brain"
        case "codex": return "quote.bubble"
        case "git", "lazygit", "tig": return "arrow.triangle.branch"
        case "ssh", "mosh", "tailscale": return "network"
        case "whir-box": return "cube"
        case "docker", "podman", "kubectl": return "shippingbox"
        case "diff", "vimdiff": return "arrow.left.arrow.right"
        case "python", "python3", "node", "bun", "deno", "ruby", "go", "cargo", "rustc":
            return "chevron.left.forwardslash.chevron.right"
        case "nano", "pico", "micro": return "doc.text"
        case "less", "more", "bat": return "doc.plaintext"
        case "npm", "pnpm", "yarn": return "shippingbox"
        case "man": return "book"
        default: return nil
        }
    }
}
