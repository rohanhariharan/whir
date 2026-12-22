import Foundation

/// What shells in panes need from disk: `jet` on their path, whatever the app
/// itself is called and wherever it is installed, and the startup files that
/// let zsh, bash and fish say how each command ended.
enum CommandLink {
    static var directory: URL {
        URL(fileURLWithPath: Control.serverPath).deletingLastPathComponent().appendingPathComponent("bin", isDirectory: true)
    }

    /// Where the startup files Jet gives shells live: zsh/.zshenv,
    /// bash/whir.bash and fish/whir.fish.
    static var startupFolder: URL { directory.deletingLastPathComponent() }

    /// Before the first shell opens, or it would go without.
    static func installShellStartup() {
        for (resource, type, place) in [("shell", "zsh", "zsh/.zshenv"), ("shell", "bash", "bash/whir.bash"), ("shell", "fish", "fish/whir.fish")] {
            guard let source = Bundle.module.url(forResource: resource, withExtension: type),
                  let script = try? Data(contentsOf: source) else { continue }
            let file = startupFolder.appendingPathComponent(place)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? script.write(to: file, options: .atomic)
        }
    }

    static func install() {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return }
        let files = FileManager.default
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        // `whir` still works, for scripts and agents that learnt it.
        for name in ["jet", "whir"] {
            let link = directory.appendingPathComponent(name)
            try? files.removeItem(at: link)
            try? files.createSymbolicLink(at: link, withDestinationURL: executable)
        }
    }
}
