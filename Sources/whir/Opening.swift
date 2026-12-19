import AppKit
import UniformTypeIdentifiers

/// Scripts, folders and ssh links that macOS hands to Whir, as it does to
/// whichever terminal you have made the default.
@MainActor
enum Opening {
    static func open(_ url: URL, in tabs: TabHost) {
        if url.scheme?.lowercased() == "ssh" {
            guard let command = ssh(url) else { return refuse("Whir can’t open that ssh link", "It has something in it other than a name, a computer and a port.") }
            run(command, in: nil, tabs)
            return
        }
        guard url.isFileURL else { return }
        // A name that could press keys is nobody's honest mistake.
        guard !url.path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            return refuse("Whir can’t open that file", "There are control characters in its name.")
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return }
        if isFolder.boolValue { return run(nil, in: url.path, tabs) }

        // Scripts saved without permission to run still can, through zsh.
        let path = "'" + url.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let command = FileManager.default.isExecutableFile(atPath: url.path) ? path : "zsh \(path)"
        // From the internet: opening it by accident shouldn't be enough.
        if getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) >= 0 {
            let alert = NSAlert()
            alert.messageText = "Run “\(url.lastPathComponent)”?"
            alert.informativeText = "It came from the internet, and can do anything on this Mac that you can."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Run")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        run(command, in: nil, tabs)
    }

    /// Only a plain address: the rest of what ssh can be told runs programs.
    static func ssh(_ url: URL) -> String? {
        guard let host = url.host(percentEncoded: false), host.wholeMatch(of: #/[A-Za-z0-9_]([A-Za-z0-9._:-]{0,252})/#) != nil,
              url.password(percentEncoded: false) == nil else { return nil }
        var command = "ssh"
        if let port = url.port { command += " -p \(port)" }
        if let user = url.user(percentEncoded: false) {
            guard user.wholeMatch(of: #/[A-Za-z0-9_][A-Za-z0-9._-]{0,63}/#) != nil else { return nil }
            command += " \(user)@\(host)"
        } else {
            command += " \(host)"
        }
        return command
    }

    private static func run(_ command: String?, in folder: String?, _ tabs: TabHost) {
        let terminal = TerminalView(directory: folder)
        if let command { terminal.run(command) }
        tabs.addSession(terminal, to: tabs.activeWorkspace, show: true)
        tabs.window?.makeKeyAndOrderFront(nil)
    }

    private static func refuse(_ title: String, _ reason: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = reason
        alert.runModal()
    }
}

/// The app macOS opens scripts and ssh links with.
enum DefaultTerminal {
    private static let types = [UTType.unixExecutable, UTType("com.apple.terminal.shell-script")].compactMap { $0 }
    private static let apple = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")

    /// A bare build isn't an app macOS could open.
    static var canBe: Bool { Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil }

    static var isWhir: Bool {
        types.allSatisfy { type in
            NSWorkspace.shared.urlForApplication(toOpen: type).flatMap(Bundle.init)?.bundleIdentifier == Bundle.main.bundleIdentifier
        }
    }

    static func set(whir: Bool) async throws {
        let app = whir ? Bundle.main.bundleURL : apple
        for type in types { try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type) }
        try await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "ssh")
    }
}
