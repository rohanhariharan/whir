import AppKit
import CryptoKit

/// Puts a newer Jet in place of this one. Only one that was signed with the
/// key whose other half is in this app's Info.plist: whoever could change the
/// website still couldn't put anything on your Mac. Without that key, updates
/// are downloaded by hand.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum Stage: Equatable { case idle, downloading(Double), installing }
    @Published private(set) var stage = Stage.idle
    @Published private(set) var problem: String?

    /// Quits and opens the new one, keeping what is in the panes.
    var restart: ((URL) -> Void)?
    /// Asks first, when what is in the panes can't be kept.
    var mayRestart: (() -> Bool)?

    struct Release: Codable, Equatable {
        var version: String
        var sha256: String?
        var signature: String?
        /// What is new, one change to a line, signed apart from the download so
        /// that versions before this one still read the rest.
        var changes: [String]?
        /// When it was made, as 2026-12-21. Signed with the changes.
        var date: String?
        var changesSignature: String?

        /// What is signed. The version is in it, so an old release can't be
        /// passed off as a new one.
        static func message(version: String, sha256: String) -> Data { Data("whir-update\n\(version)\n\(sha256)".utf8) }

        static func changesMessage(version: String, date: String, changes: [String]) -> Data {
            Data((["whir-changes", version, date] + changes).joined(separator: "\n").utf8)
        }

        /// What is new, if it is what Jet's maker wrote.
        var signedChanges: Changes? {
            guard let changes, !changes.isEmpty, let key = Updater.key,
                  let signature = changesSignature.flatMap({ Data(base64Encoded: $0) }),
                  key.isValidSignature(signature, for: Self.changesMessage(version: version, date: date ?? "", changes: changes)) else { return nil }
            return Changes(version: version, date: date ?? "", lines: changes)
        }
    }

    /// What is new in a version, ready to show.
    struct Changes: Equatable {
        var version: String
        var date: String
        var lines: [String]

        /// A line and the commit it ends with, as "Marks in fish (cf54349)".
        static func split(_ line: String) -> (text: String, commit: String?) {
            guard let match = line.firstMatch(of: #/\s*\(([0-9a-f]{7,40})\)$/#) else { return (line, nil) }
            return (String(line[..<match.range.lowerBound]), String(match.1))
        }

        var saved: [String: Any] { ["version": version, "date": date, "lines": lines] }
        init(version: String, date: String, lines: [String]) { (self.version, self.date, self.lines) = (version, date, lines) }
        init?(saved: [String: Any]?) {
            guard let version = saved?["version"] as? String, let lines = saved?["lines"] as? [String], !lines.isEmpty else { return nil }
            self.init(version: version, date: saved?["date"] as? String ?? "", lines: lines)
        }

    }

    struct Problem: LocalizedError {
        var errorDescription: String?
        init(_ words: String) { errorDescription = words }
    }

    fileprivate static let key = (Bundle.main.object(forInfoDictionaryKey: "WhirUpdateKey") as? String)
        .flatMap { Data(base64Encoded: $0) }.flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }

    /// Whether this copy can be replaced, and by this release.
    static func canInstall(_ release: Release?) -> Bool {
        let app = Bundle.main.bundleURL
        // Opened straight from a download, macOS runs a copy from elsewhere.
        return key != nil && release?.signature != nil && release?.sha256 != nil && app.pathExtension == "app"
            && !app.path.contains("/AppTranslocation/") && FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
            && FileManager.default.isWritableFile(atPath: app.path)
    }

    static func isGenuine(_ release: Release, _ key: Curve25519.Signing.PublicKey) -> Bool {
        guard let sha256 = release.sha256, let signature = release.signature.flatMap({ Data(base64Encoded: $0) }) else { return false }
        return key.isValidSignature(signature, for: Release.message(version: release.version, sha256: sha256))
    }

    func report(_ problem: String) { self.problem = problem }

    func install(_ release: Release) {
        guard stage == .idle, mayRestart?() ?? true else { return }
        problem = nil
        stage = .downloading(0)
        Task {
            do {
                guard let key = Self.key, Self.isGenuine(release, key) else { throw Problem("This update isn’t signed by Jet’s maker, so it wasn’t installed.") }
                let address = URL(string: "https://ptype.app/downloads/whir-\(release.version)-macos-universal.zip")!
                let zip = try await download(address)
                defer { try? FileManager.default.removeItem(at: zip) }
                stage = .installing
                let app = Bundle.main.bundleURL, identifier = Bundle.main.bundleIdentifier
                try await Task.detached { try Self.replace(app, with: zip, release, identifier: identifier) }.value
                stage = .idle
                // For the new version to show once it opens.
                if let changes = release.signedChanges { UserDefaults.standard.set(changes.saved, forKey: Updates.changesKey) }
                restart?(app)
            } catch {
                stage = .idle
                problem = error is URLError ? "The download didn’t finish. Check your connection and try again." : error.localizedDescription
            }
        }
    }

    private func download(_ address: URL) async throws -> URL {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        var request = URLRequest(url: address)
        request.setValue("Jet", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        let progress = Progress { [weak self] done in Task { @MainActor in if case .downloading = self?.stage { self?.stage = .downloading(done) } } }
        let session = URLSession(configuration: configuration, delegate: progress, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (file, response) = try await session.download(for: request, delegate: progress)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: file)
            throw Problem("ptype.app doesn’t have that version ready to download.")
        }
        return file
    }

    private final class Progress: NSObject, URLSessionDownloadDelegate {
        let tell: (Double) -> Void
        init(_ tell: @escaping (Double) -> Void) { self.tell = tell }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) { watch(task) }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
        private var watching: NSKeyValueObservation?
        private func watch(_ task: URLSessionTask) {
            watching = task.progress.observe(\.fractionCompleted) { [tell] progress, _ in tell(progress.fractionCompleted) }
        }
    }

    /// Check everything about it, then swap it in, in one step.
    nonisolated static func replace(_ app: URL, with zip: URL, _ release: Release, identifier: String?) throws {
        let data = try Data(contentsOf: zip, options: .mappedIfSafe)
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == release.sha256 else {
            throw Problem("The download isn’t what was signed, so it wasn’t installed.")
        }
        let files = FileManager.default
        // On the same disk, so the swap is a rename.
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? files.removeItem(at: folder) }
        try run("/usr/bin/ditto", "-x", "-k", zip.path, folder.path)
        // Updates still come wrapped as Whir.app, which is all that copies from
        // before the new name will take.
        let new = ["Jet.app", "Whir.app"].map { folder.appendingPathComponent($0) }.first { files.fileExists(atPath: $0.path) }
            ?? folder.appendingPathComponent("Whir.app")
        let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == identifier, info?["CFBundleShortVersionString"] as? String == release.version else {
            throw Problem("The download isn’t Jet \(release.version), so it wasn’t installed.")
        }
        try run("/usr/bin/codesign", "--verify", "--deep", "--strict", new.path)
        _ = try files.replaceItemAt(app, withItemAt: new)
    }

    private nonisolated static func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        (process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Problem("The download is damaged, so it wasn’t installed.") }
    }
}
