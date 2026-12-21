import CryptoKit
import Foundation

/// The Linux kernels boxes can start with. A few small ones Whir knows, each
/// checked against the checksum it was tested with, and any file of your own.
/// Each box keeps the kernel it was made with; new boxes get the default.
enum Kernels {
    struct Known {
        var id: String
        var name: String
        var linux: String
        /// Where it comes from: an archive, and the file in it.
        var archive: String
        var archiveSHA: String
        var size: Int
        var kernelSHA: String
        var note: String
    }

    /// Kata Containers' guest kernels: small, and made for VMs like these.
    static let known: [Known] = [
        Known(
            id: "kata-4.5", name: "Kata 4.5", linux: "6.18.62",
            archive: "https://github.com/kata-containers/kata-containers/releases/download/4.5.0/kata-static-substrate-4.5.0-arm64.tar.zst",
            archiveSHA: "0d4f6e60f176226dc3419d0bfbf5670da596055a85f2009abaad424807f80ef6", size: 38_916_567,
            kernelSHA: "dbe1ff1bbc30e2771676a16a88eb397ad3e9884cba7c5b1db2bd576dc449fe40",
            note: "The newest. A 37 MB download."
        ),
        Known(
            id: "kata-4.4", name: "Kata 4.4", linux: "6.18.62",
            archive: "https://github.com/kata-containers/kata-containers/releases/download/4.4.0/kata-static-substrate-4.4.0-arm64.tar.zst",
            archiveSHA: "227cb3de0e98da47d5d9b3c48f263aa81e232345e6b1ce56de4dc374cf178e41", size: 38_348_343,
            kernelSHA: "daa09cde28472ee6afad203a20c94a6ce1c96c9d8dffafdd4c0e87c59262d64a",
            note: "The one before. A 36 MB download."
        ),
        Known(
            id: "kata-3.17", name: "Kata 3.17", linux: "6.12.28",
            archive: "https://github.com/kata-containers/kata-containers/releases/download/3.17.0/kata-static-3.17.0-arm64.tar.xz",
            archiveSHA: "647c7612e6edf789d5e14698c48c99d8bac15ad139ffaa1c8bb7d229f748d181", size: 290_581_648,
            kernelSHA: "67bac9f416af4cdc9b151e4ba4962d6515e0ad7acc53816761cf964aa6af6ea0",
            note: "The one Apple's Containerization is tested with. Only comes in a 277 MB download."
        ),
    ]

    static let standard = "kata-4.5"

    static var folder: URL { Boxes.root.appendingPathComponent("kernels") }
    static func file(_ id: String) -> URL { folder.appendingPathComponent("\(id)/vmlinux") }
    static func isInstalled(_ id: String) -> Bool { FileManager.default.fileExists(atPath: file(id).path) }

    /// For new boxes: Settings' choice, if it is still here.
    static var chosen: String {
        let id = Preferences.boxKernel ?? standard
        return isInstalled(id) || known.contains { $0.id == id } ? id : standard
    }

    struct Installed: Identifiable, Equatable {
        var id: String
        var name: String
        var detail: String
        var isKnown: Bool
        var size: Int
    }

    /// The kernels on this Mac, known ones first.
    static func installed() -> [Installed] {
        moveOldKernel()
        let ids = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter(isInstalled)
        return ids.map { id in
            let size = (try? FileManager.default.attributesOfItem(atPath: file(id).path)[.size] as? Int) ?? 0
            if let known = known.first(where: { $0.id == id }) {
                return Installed(id: id, name: known.name, detail: "Linux \(known.linux)", isKnown: true, size: size)
            }
            let name = (try? String(contentsOf: folder.appendingPathComponent("\(id)/name"), encoding: .utf8)) ?? id
            return Installed(id: id, name: name, detail: "Your own", isKnown: false, size: size)
        }.sorted { a, b in
            let order = { (id: String) in known.firstIndex { $0.id == id } ?? known.count }
            return (order(a.id), a.name) < (order(b.id), b.name)
        }
    }

    /// Before 0.8 there was one kernel, at boxes/vmlinux.
    private static func moveOldKernel() {
        let old = Boxes.root.appendingPathComponent("vmlinux")
        guard FileManager.default.fileExists(atPath: old.path), !isInstalled("kata-3.17") else { return }
        try? FileManager.default.createDirectory(at: file("kata-3.17").deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: old, to: file("kata-3.17"))
    }

    /// The kernel's file, fetching it first if it is a known one not here yet.
    static func ensure(_ id: String, progress: (String) -> Void) throws -> URL {
        moveOldKernel()
        if isInstalled(id) { return file(id) }
        guard let known = known.first(where: { $0.id == id }) else { throw CommandError("there is no kernel \(id); see whir box kernels") }
        progress("Getting \(known.name) (Linux \(known.linux)) for boxes, once.")
        try download(known, progress: { _ in })
        return file(id)
    }

    // MARK: - Getting one

    /// Download, check and unpack a known kernel. Runs off the main thread;
    /// `progress` hears how far along the download is, 0 to 1.
    static func download(_ kernel: Known, progress: @escaping (Double) -> Void) throws {
        let work = folder.appendingPathComponent(".download-\(kernel.id)-\(getpid())")
        try? FileManager.default.removeItem(at: work)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let archive = work.appendingPathComponent(URL(string: kernel.archive)!.lastPathComponent)
        try fetch(URL(string: kernel.archive)!, to: archive, expected: kernel.size, progress: progress)
        guard sha256(archive) == kernel.archiveSHA else { throw CommandError("the download of \(kernel.name) isn't what was expected, so it wasn't used") }
        guard run("/usr/bin/tar", ["-xf", archive.path, "-C", work.path, "--include", "*kata-containers/vmlinux*"]) == 0 else {
            throw CommandError("couldn't unpack \(kernel.name)")
        }
        let found = FileManager.default.enumerator(at: work, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.first { $0.lastPathComponent == "vmlinux.container" }
        guard let real = found?.resolvingSymlinksInPath(), sha256(real) == kernel.kernelSHA else {
            throw CommandError("the kernel in \(kernel.name) isn't what was expected, so it wasn't used")
        }
        let target = file(kernel.id)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: real, to: target)
    }

    /// Use a kernel file of your own. It has to be an uncompressed arm64 Linux
    /// kernel with virtio and vsock, as Kata's are.
    static func add(_ source: URL) throws -> String {
        guard let handle = try? FileHandle(forReadingFrom: source), let head = try? handle.read(upToCount: 64), head.count == 64 else {
            throw CommandError("couldn't read \(source.lastPathComponent)")
        }
        try? handle.close()
        // An arm64 kernel Image says "ARM\x64" at byte 56.
        guard head[56] == 0x41, head[57] == 0x52, head[58] == 0x4d, head[59] == 0x64 else {
            throw CommandError("\(source.lastPathComponent) isn't an arm64 Linux kernel; boxes need an uncompressed one, like Kata's vmlinux")
        }
        let base = "own-" + String(source.deletingPathExtension().lastPathComponent.lowercased()
            .map { $0.isLetter && $0.isASCII || $0.isNumber ? $0 : "-" }).prefix(24)
        var id = base, number = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(id).path) { id = "\(base)-\(number)"; number += 1 }
        let target = file(id)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: target)
        try source.lastPathComponent.write(to: folder.appendingPathComponent("\(id)/name"), atomically: true, encoding: .utf8)
        return id
    }

    /// Boxes that were made with it keep a copy of nothing, so it can only go
    /// once none uses it.
    static func remove(_ id: String) throws {
        let users = Boxes.all().filter { Boxes.kernel(of: $0) == id }
        guard users.isEmpty else { throw CommandError("\(users.joined(separator: ", ")) \(users.count == 1 ? "uses" : "use") it; remove \(users.count == 1 ? "that box" : "those boxes") first") }
        try FileManager.default.removeItem(at: folder.appendingPathComponent(id))
    }

    // MARK: - Pieces

    static func sha256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try? handle.read(upToCount: 4 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// curl, reading how much has arrived as it goes.
    private static func fetch(_ url: URL, to file: URL, expected: Int, progress: @escaping (Double) -> Void) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-fsSL", "-o", file.path, url.absoluteString]
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        while process.isRunning {
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            progress(min(1, Double(size) / Double(max(expected, 1))))
            usleep(200_000)
        }
        guard process.terminationStatus == 0 else {
            let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw CommandError("couldn't download \(url.lastPathComponent)" + (said.isEmpty ? "" : ": " + said))
        }
        progress(1)
    }

    @discardableResult
    private static func run(_ path: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
