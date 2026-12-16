import Foundation

/// Puts `whir` on the path of every shell in a pane, whatever the app itself is
/// called and wherever it is installed.
enum CommandLink {
    static var directory: URL {
        URL(fileURLWithPath: Control.serverPath).deletingLastPathComponent().appendingPathComponent("bin", isDirectory: true)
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
