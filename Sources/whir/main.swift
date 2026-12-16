import AppKit

// With a command this is the client: `whir split right`, `whir read p2`. With
// none, or with the switches macOS passes when it launches an app, it is the app.
let words = Array(CommandLine.arguments.dropFirst())
if words.count == 2, words[0] == Keeping.argument { Keeper.run(path: words[1]) }
if let first = words.first, !first.hasPrefix("-NS"), !first.hasPrefix("-Apple"), !first.hasPrefix("-psn") {
    exit(Client.run(words))
}

Preferences.registerDefaults()
let app = NSApplication.shared

if let appearance = ProcessInfo.processInfo.environment["WHIR_APPEARANCE"] {
    app.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
} else {
    Preferences.applyAppearance()
}

let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
Fonts.register()

// The Dock icon, from the same art as the site: the pixel w on the field. A
// packaged app has its own already, which people can change in Finder.
if Bundle.main.bundleIdentifier == nil,
   let url = Bundle.module.url(forResource: "whir", withExtension: "icns"),
   let icon = NSImage(contentsOf: url) {
    app.applicationIconImage = icon
}
app.setActivationPolicy(ProcessInfo.processInfo.environment["WHIR_BACKGROUND"] == nil ? .regular : .accessory)
app.run()
