import Darwin
import Foundation

/// Boxes: small Linux VMs, each with one folder from this Mac shared in at the
/// same path. Each runs in a `whir-box` process of its own, which outlives the
/// window as keepers do. To the rest of Whir a box is one more computer, reached
/// over ssh with a key only Whir has, so panes, tmux, marks and tunnels work on
/// it as on any other.
extension RemoteHost {
    /// The box it is, if it is one.
    var box: String? { name.hasPrefix(Boxes.prefix) ? String(name.dropFirst(Boxes.prefix.count)) : nil }
    /// What to call it in the window: a box by its own name.
    var shown: String { box ?? destination }
    /// What runs a pane on it, for its icon.
    var program: String { box == nil ? "ssh" : "whir-box" }
}

enum Boxes {
    /// Where everything lives: the image, the kernel, and a folder per box.
    static var root: URL {
        if let given = ProcessInfo.processInfo.environment["WHIR_BOXES"] { return URL(fileURLWithPath: given) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("whir/boxes")
    }

    static func folder(of name: String) -> URL { root.appendingPathComponent("box/\(name)") }
    /// The kernel a box was made with; boxes from before there was a choice
    /// had Kata 3.17.
    static func kernel(of name: String) -> String {
        (try? String(contentsOf: folder(of: name).appendingPathComponent("kernel"), encoding: .utf8)) ?? "kata-3.17"
    }

    /// The image a box was made on. Its disk only holds its changes to that
    /// image, so it keeps it; boxes from before the agents were in it had "base".
    static func image(of name: String) -> String {
        (try? String(contentsOf: folder(of: name).appendingPathComponent("image"), encoding: .utf8)) ?? "base"
    }

    /// What its own disk takes, in bytes: the disk file is sparse, so this is
    /// what is written, not how big it could grow.
    static func diskUse(of name: String) -> Int {
        var info = stat()
        guard stat(folder(of: name).appendingPathComponent("disk.ext4").path, &info) == 0 else { return 0 }
        return Int(info.st_blocks) * 512
    }

    /// The folder from this Mac a box was made for.
    static func sharedFolder(of name: String) -> String? {
        try? String(contentsOf: folder(of: name).appendingPathComponent("folder"), encoding: .utf8)
    }

    /// The boxes made for this folder, or a folder inside it.
    static func boxes(for folder: String) -> [String] {
        all().filter { name in sharedFolder(of: name).map { $0 == folder || $0.hasPrefix(folder + "/") } ?? false }
    }

    /// Start one without holding up the window.
    static func startInBackground(_ name: String, folder: String, settings: Settings = Settings()) async throws -> Box {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result { try start(name, folder: folder, settings: settings, say: { _ in }) })
            }
        }
    }

    /// Remove the boxes made for a folder that is going.
    static func removeInBackground(for folder: String) async -> [String] {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let names = boxes(for: folder)
                for name in names { try? remove(name) }
                done.resume(returning: names)
            }
        }
    }

    /// From a folder or branch name, made safe, with a number if it is taken.
    static func freeName(from words: String) -> String {
        let base = String(words.lowercased().map { $0.isLetter && $0.isASCII || $0.isNumber && $0.isASCII ? $0 : "-" })
            .trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(24)
        let stem = base.isEmpty ? "box" : String(base)
        let taken = Set(all())
        var name = stem, number = 2
        while taken.contains(name) { name = "\(stem)-\(number)"; number += 1 }
        return name
    }

    static let currentImage = "base-2"
    static func imageFile(_ name: String) -> URL { root.appendingPathComponent(name + ".ext4") }

    /// The agents whose sign-ins boxes share: one folder each, signed into once
    /// in any box. Your Mac keeps Claude Code's in the Keychain, which Linux
    /// can't read, so these are the boxes' own and not your Mac's.
    static let signIns: [(id: String, name: String, inside: String)] = [
        ("claude", "Claude Code", "/root/.claude"),
        ("opencode", "OpenCode", "/root/.local/share/opencode"),
        ("codex", "Codex", "/root/.codex"),
    ]
    static func signInFolder(_ id: String) -> URL { root.appendingPathComponent("sign-ins/\(id)") }

    /// What ssh knows a box by.
    static let prefix = "whir-box-"
    static func host(_ name: String) -> RemoteHost { RemoteHost(name: prefix + name) }

    /// For a pane on a box: go to its folder.
    static func startLine(for host: RemoteHost) -> String? {
        guard host.name.hasPrefix(prefix), let box = state(of: String(host.name.dropFirst(prefix.count))) else { return nil }
        return "cd " + TerminalView.quoted(box.folder)
    }

    /// Lower case, digits and dashes, as a host name can be.
    static func isName(_ name: String) -> Bool { name.wholeMatch(of: #/[a-z0-9][a-z0-9-]{0,30}/#) != nil }

    /// Why boxes can't run here, if they can't.
    static var unavailable: String? {
        #if arch(arm64)
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0)) else {
            return "boxes need macOS 26 or later"
        }
        return helper == nil ? "this Whir has no whir-box helper" : nil
        #else
        return "boxes need a Mac with Apple silicon"
        #endif
    }

    /// The program a box runs in: in the app, or beside a build of it.
    static var helper: String? {
        if let given = ProcessInfo.processInfo.environment["WHIR_BOX_HELPER"] { return given }
        // Where this program really is. Not how it was typed: in a pane `whir`
        // is a bare name, found through a link in Whir's own folder.
        var size = UInt32(PATH_MAX)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0, let real = realpath(buffer, nil) else { return nil }
        let executable = URL(fileURLWithPath: String(cString: real))
        free(real)
        // Whir.app/Contents/MacOS/whir, beside Whir.app/Contents/Helpers.
        var candidates = [executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Helpers/whir-box")]
        // A build of Whir: its Box package is a few folders up.
        var folder = executable.deletingLastPathComponent()
        for _ in 0..<6 {
            folder = folder.deletingLastPathComponent()
            candidates.append(folder.appendingPathComponent("Box/.build/release/whir-box"))
        }
        return candidates.map(\.standardizedFileURL.path).first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: - What there is

    struct Box: Equatable {
        var name: String
        var folder: String
        var pid: Int32
        var started: Date
        var address: String?
        var ready: Bool
        var cpus: Int
        /// Given and in use, in MB and bytes.
        var memory: Int
        var used: UInt64?
    }

    /// The boxes that are running, by name.
    static func running() -> [Box] {
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("box").path)) ?? []
        return folders.sorted().compactMap(state)
    }

    /// Every box there is, running or not.
    static func all() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("box").path)) ?? [])
            .filter(isName).sorted()
    }

    static func state(of name: String) -> Box? {
        let file = folder(of: name).appendingPathComponent("state.json")
        guard let data = try? Data(contentsOf: file),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = object["pid"] as? Int, kill(pid_t(pid), 0) == 0 || errno == EPERM
        else { return nil }
        return Box(
            name: name, folder: object["folder"] as? String ?? "", pid: pid_t(pid),
            started: Date(timeIntervalSince1970: object["started"] as? Double ?? 0),
            address: object["address"] as? String, ready: object["ready"] as? Bool ?? false,
            cpus: object["cpus"] as? Int ?? 0, memory: object["memory"] as? Int ?? 0,
            used: (object["used"] as? NSNumber)?.uint64Value
        )
    }

    /// The ssh config for a box's panes. Only Whir's own: yours is never read.
    static func sshConfig(for host: String) -> String? {
        guard host.hasPrefix(prefix) else { return nil }
        let file = folder(of: String(host.dropFirst(prefix.count))).appendingPathComponent("ssh/config")
        return FileManager.default.fileExists(atPath: file.path) ? file.path : nil
    }

    // MARK: - Starting

    struct Settings {
        var cpus = Preferences.boxCPUs
        var memory = Preferences.boxMemory
        var kernel: String?
    }

    /// Start a box for `folder`, making it first if it is new. `say` hears how
    /// it is going, for the slow parts.
    static func start(_ name: String, folder: String, settings: Settings = Settings(), say: (String) -> Void) throws -> Box {
        if let reason = unavailable { throw CommandError(reason) }
        guard let helper else { throw CommandError("this Whir has no whir-box helper") }
        if let box = state(of: name) {
            guard box.folder == folder else { throw CommandError("box \(name) is running for \(box.folder)") }
            return box
        }
        let home = self.folder(of: name)
        let known = home.appendingPathComponent("folder")
        if let kept = try? String(contentsOf: known, encoding: .utf8), kept != folder {
            throw CommandError("box \(name) is for \(kept); remove it first, or use another name")
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let isNew = !FileManager.default.fileExists(atPath: known.path)
        let kernelID = isNew ? settings.kernel ?? Kernels.chosen : kernel(of: name)
        let kernelFile = try Kernels.ensure(kernelID, progress: say)
        let imageName = isNew ? currentImage : image(of: name)
        let common = ["--root", root.path, "--kernel", kernelFile.path, "--image", imageName]
        if !FileManager.default.fileExists(atPath: imageFile(imageName).path) {
            guard imageName == currentImage else { throw CommandError("the image box \(name) was made on is gone; remove the box and make it again") }
            say("Making the image boxes start from, with Claude Code, OpenCode and Codex in it. This happens once and takes a few minutes.")
            let result = runHelper(helper, ["prepare"] + common, echo: say)
            guard result == 0, FileManager.default.fileExists(atPath: imageFile(imageName).path) else { throw CommandError("couldn't make the box image") }
        }
        try FileManager.default.createDirectory(at: home.appendingPathComponent("run"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("ssh"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try folder.write(to: known, atomically: true, encoding: .utf8)
        if isNew {
            try kernelID.write(to: home.appendingPathComponent("kernel"), atomically: true, encoding: .utf8)
            try imageName.write(to: home.appendingPathComponent("image"), atomically: true, encoding: .utf8)
        }
        try makeKeys(for: name, in: home)

        var shares: [String] = []
        for agent in signIns where Preferences.boxSignIns.contains(agent.id) {
            let place = signInFolder(agent.id)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            shares += ["--share", place.path + ":" + agent.inside]
        }
        let log = home.appendingPathComponent("log").path
        let arguments = ["run"] + common + [
            "--name", name, "--folder", folder, "--box", home.path,
            "--cpus", String(settings.cpus), "--memory", String(settings.memory),
        ] + shares
        guard spawn(helper, arguments, log: log) else { throw CommandError("couldn't start whir-box") }
        // A box answers ssh within a second or two of starting.
        let deadline = Date().addingTimeInterval(45)
        var seen: Box?
        while Date() < deadline {
            usleep(100_000)
            seen = state(of: name)
            if let box = seen, box.ready, box.address != nil {
                try writeConfig(for: box, in: home)
                return box
            }
        }
        let tail = (try? String(contentsOfFile: log, encoding: .utf8))?.components(separatedBy: "\n").suffix(12).joined(separator: "\n") ?? ""
        if let box = seen { kill(box.pid, SIGTERM) }
        throw CommandError("box \(name) didn't start" + (tail.isEmpty ? "" : ":\n" + tail))
    }

    /// Start a box that has stopped, with the folder it was made for.
    static func startAgain(_ name: String) throws -> Box {
        guard let folder = try? String(contentsOf: self.folder(of: name).appendingPathComponent("folder"), encoding: .utf8) else {
            throw CommandError("there is no box \(name)")
        }
        return try start(name, folder: folder, say: { _ in })
    }


    /// Whir's key into the box, and the box's own key, so ssh knows it is the
    /// right one without asking.
    private static func makeKeys(for name: String, in home: URL) throws {
        let ssh = home.appendingPathComponent("ssh"), run = home.appendingPathComponent("run")
        for (file, comment) in [(ssh.appendingPathComponent("id"), "whir"), (ssh.appendingPathComponent("host"), prefix + name)]
        where !FileManager.default.fileExists(atPath: file.path) {
            guard Self.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", comment, "-f", file.path]) == 0 else {
                throw CommandError("couldn't make a key for the box")
            }
        }
        let manager = FileManager.default
        for (from, to) in [("ssh/id.pub", "run/authorized_keys"), ("ssh/host", "run/host_key")] {
            let target = home.appendingPathComponent(to)
            try? manager.removeItem(at: target)
            try manager.copyItem(at: home.appendingPathComponent(from), to: target)
        }
        let hostKey = try String(contentsOf: ssh.appendingPathComponent("host.pub"), encoding: .utf8)
            .split(separator: " ").prefix(2).joined(separator: " ")
        try "\(prefix + name) \(hostKey)\n".write(to: ssh.appendingPathComponent("known_hosts"), atomically: true, encoding: .utf8)
        _ = run
    }

    /// Where the box is this time: its address can change from one start to the next.
    private static func writeConfig(for box: Box, in home: URL) throws {
        let ssh = home.appendingPathComponent("ssh")
        func quoted(_ path: String) -> String { "\"\(path)\"" }
        let text = """
            Host \(prefix + box.name)
              HostName \(box.address ?? "")
              User root
              IdentityFile \(quoted(ssh.appendingPathComponent("id").path))
              IdentitiesOnly yes
              UserKnownHostsFile \(quoted(ssh.appendingPathComponent("known_hosts").path))
              HostKeyAlias \(prefix + box.name)
              StrictHostKeyChecking yes
              LogLevel ERROR

            """
        try text.write(to: ssh.appendingPathComponent("config"), atomically: true, encoding: .utf8)
    }

    // MARK: - Stopping

    @discardableResult
    static func stop(_ name: String) -> Bool {
        guard let box = state(of: name) else { return false }
        kill(box.pid, SIGTERM)
        for _ in 0..<100 where kill(box.pid, 0) == 0 { usleep(100_000) }
        return true
    }

    /// Stop it, and throw away its disk and keys. The folder it was given is
    /// yours and stays as it is.
    static func remove(_ name: String) throws {
        stop(name)
        let home = folder(of: name)
        guard FileManager.default.fileExists(atPath: home.path) else { throw CommandError("there is no box \(name)") }
        try FileManager.default.removeItem(at: home)
    }

    // MARK: - Programs

    @discardableResult
    private static func run(_ path: String, _ arguments: [String], quiet: Bool = true) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        if quiet {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }
        guard (try? process.run()) != nil else { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// The helper in the foreground, a line of what it says at a time.
    private static func runHelper(_ path: String, _ arguments: [String], echo: (String) -> Void) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return -1 }
        var rest = Data()
        while case let chunk = pipe.fileHandleForReading.availableData, !chunk.isEmpty {
            rest.append(chunk)
            while let end = rest.firstIndex(of: 0x0a) {
                let line = String(decoding: rest[..<end], as: UTF8.self)
                rest.removeSubrange(...end)
                if !line.isEmpty { echo(line) }
            }
        }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// The helper on its own, in a session of its own, so it outlives whoever
    /// started it.
    private static func spawn(_ path: String, _ arguments: [String], log: String) -> Bool {
        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&files, 1, log, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_adddup2(&files, 1, 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setflags(&attributes, Int16(
            POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        ))
        let words = ([path] + arguments).map { strdup($0) } + [nil]
        let environment = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for word in words + environment { free(word) } }
        var pid: pid_t = 0
        return posix_spawn(&pid, path, &files, &attributes, words, environment) == 0
    }
}
