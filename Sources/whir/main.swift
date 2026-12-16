import AppKit

// Client mode: `whir split right`, `whir close`, `whir focus left`.
// No arguments means the app.
let arguments = CommandLine.arguments.dropFirst()
if !arguments.isEmpty {
    let command = arguments.joined(separator: " ")
    if Control.send(command) {
        exit(0)
    }
    FileHandle.standardError.write("whir: no running instance\n".data(using: .utf8)!)
    exit(1)
}

Preferences.registerDefaults()
let app = NSApplication.shared

if let appearance = ProcessInfo.processInfo.environment["WHIR_APPEARANCE"] {
    app.appearance = NSAppearance(named: appearance == "light" ? .aqua : .darkAqua)
}

let delegate = AppDelegate()
app.delegate = delegate
Fonts.register()
app.setActivationPolicy(.regular)
app.run()
