import Foundation

/// What shells in panes need from disk: `whir` on their path, whatever the app
/// itself is called and wherever it is installed, and zsh's note of how each
/// command ended.
enum CommandLink {
    static var directory: URL {
        URL(fileURLWithPath: Control.serverPath).deletingLastPathComponent().appendingPathComponent("bin", isDirectory: true)
    }

    /// zsh looks for its startup files here first. Nil for other shells, whose
    /// commands then end without saying how.
    static func zshFolder(for shell: String) -> String? {
        guard (shell as NSString).lastPathComponent == "zsh" else { return nil }
        let folder = directory.deletingLastPathComponent().appendingPathComponent("zsh", isDirectory: true)
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(".zshenv").path) ? folder.path : nil
    }

    /// Before the first shell opens, or it would go without.
    static func installShellStartup() {
        guard let source = Bundle.module.url(forResource: "shell", withExtension: "zsh"),
              let script = try? Data(contentsOf: source) else { return }
        let folder = directory.deletingLastPathComponent().appendingPathComponent("zsh", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? script.write(to: folder.appendingPathComponent(".zshenv"), options: .atomic)
    }

    static func install() {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return }
        let files = FileManager.default
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        let link = directory.appendingPathComponent("whir")
        try? files.removeItem(at: link)
        try? files.createSymbolicLink(at: link, withDestinationURL: executable)
    }
}
