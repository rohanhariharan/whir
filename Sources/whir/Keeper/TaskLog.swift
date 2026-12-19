import Darwin
import Foundation

/// What a background task printed, kept as a file for a week. Its keeper writes
/// it, so nothing is missed while no window is open.
final class TaskLog {
    private let path: String
    private var file: Int32
    private var size = 0
    private var output: PlainOutput

    /// Past this the file moves aside and a new one starts, so a server left
    /// running for months takes up to twice as much.
    private static let limit = 32 << 20

    init?(path: String, isOpen: Bool) {
        guard let file = Self.open(path) else { return nil }
        self.path = path
        self.file = file
        output = PlainOutput(isOpen: isOpen)
    }

    deinit { close(file) }

    /// Output can hold secrets, so it is for you alone.
    private static func open(_ path: String) -> Int32? {
        let file = Darwin.open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0o600)
        return file >= 0 ? file : nil
    }

    func write(_ bytes: ArraySlice<UInt8>) {
        output.read(bytes)
        save()
    }

    /// The shell is gone.
    func finish() {
        output.close()
        save()
    }

    private func save() {
        let text = output.take()
        guard !text.isEmpty else { return }
        if size + text.count > Self.limit, size > 0, rename(path, path + ".old") == 0, let fresh = Self.open(path) {
            close(file)
            (file, size) = (fresh, 0)
        }
        if Control.write(Data(text), to: file) { size += text.count }
    }

    // MARK: - The folder

    /// The usual place, or beside the socket of a copy that has its own.
    static var folder: URL {
        guard (Control.serverPath as NSString).deletingLastPathComponent == Control.directory.path else {
            return URL(fileURLWithPath: Control.serverPath).deletingPathExtension().appendingPathExtension("logs")
        }
        return FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Whir", isDirectory: true)
    }

    /// Names sort by when they started. Nil if there is nowhere to write.
    static func newPath(for pane: String) -> String? {
        let folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard chmod(folder.path, 0o700) == 0 else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd-HHmmss"
        return folder.appendingPathComponent("\(format.string(from: Date()))-\(pane).log").path
    }

    private static func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.wholeMatch(of: #/\d{4}-\d\d-\d\d-\d{6}-p\d+\.log(\.old)?/#) != nil }
    }

    /// The latest one of a task that is no longer listed.
    static func latest(of pane: String) -> String? {
        names().filter { $0.hasSuffix("-\(pane).log") }.max().map { folder.appendingPathComponent($0).path }
    }

    static func removeOld(keeping used: [String]) {
        for name in names() {
            let path = folder.appendingPathComponent(name).path
            guard !used.contains(where: { path == $0 || path == $0 + ".old" }),
                  let changed = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                  Date().timeIntervalSince(changed) > 7 * 24 * 60 * 60 else { continue }
            unlink(path)
        }
    }
}
