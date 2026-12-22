import Darwin
import Foundation

/// `jet gbox …`: graphical boxes, whole computers with a screen. Jet runs one in
/// a pane, or `whir-box` runs it in a window of its own.
enum GBoxCommand {
    static let help = """
    jet gbox                               the graphical boxes, and which are running
    jet gbox new <name> --iso <file>       a computer with a screen, started from that
                                            installer; arm64 ISOs only
          --cpus n  --memory mb  --disk gb  6, 8192 and 64 unless you say
          --folder dir                      shared in: mount -t virtiofs jet /mnt
    jet gbox start <name>                  start it in a pane, or show it
          --window                          in a window of its own, which stays
                                            when Jet quits
    jet gbox stop <name> [--force]         press its power button, or pull the plug
    jet gbox snapshot <name>               the desktop as an outline, with refs
          --interactive                     only what can be pressed or typed in
    jet gbox do <name> <step> , <step> ... use it; --snapshot shows it afterwards
          click <ref or name>   fill <ref> <text>   type <text>
          press <key>...        open <program>      wait --text <words>
    jet gbox setup <name>                  put the agent those two need inside
    jet gbox eject <name>                  take the installer out, from the next start
    jet gbox insert <name> <iso>           put one back in
    jet gbox rm <name>                     throw away its disk; the ISO and folder stay
    """

    static var root: URL { Boxes.root.appendingPathComponent("gbox") }
    static func folder(_ name: String) -> URL { root.appendingPathComponent(name) }

    static func run(_ words: [String], json: Bool) -> Int32 {
        var arguments = Arguments(words)
        do {
            switch arguments.next() {
            case nil, "list": try arguments.finish(); list(json: json)
            case "new": try new(&arguments)
            case "start":
                let window = arguments.flag("--window")
                let name = try existing(&arguments)
                try arguments.finish()
                try start(name, window: window)
            case "stop":
                let force = arguments.flag("--force")
                let name = try existing(&arguments)
                try arguments.finish()
                switch running(name) {
                case nil: throw CommandError("\(name) isn't running")
                case .window(let pid): kill(pid, force ? SIGINT : SIGTERM)
                case .pane: try ask(["gbox", "stop", name] + (force ? ["--force"] : []))
                }
                for _ in 0..<100 where running(name) != nil { usleep(100_000) }
                if running(name) != nil {
                    throw CommandError("\(name) hasn't shut down yet; it may be asking in its window, or use --force", status: .timeout)
                }
            case "eject":
                let name = try existing(&arguments)
                try arguments.finish()
                var config = try read(name)
                // Without it there would be nothing at all to start from.
                var disk = stat()
                if stat(folder(name).appendingPathComponent("disk.img").path, &disk) == 0, disk.st_blocks == 0 {
                    throw CommandError("nothing is installed on \(name) yet, so it needs its installer")
                }
                config.iso = nil
                try write(config, name)
            case "insert":
                let name = try existing(&arguments)
                let iso = try path(arguments.next("iso"))
                try arguments.finish()
                var config = try read(name)
                config.iso = iso
                try write(config, name)
            case "rm", "remove":
                let name = try existing(&arguments)
                try arguments.finish()
                guard running(name) == nil else { throw CommandError("\(name) is running; stop it first") }
                try FileManager.default.removeItem(at: folder(name))
            case "help": print(help)
            case let word?: throw CommandError("there is no 'gbox \(word)'; see jet gbox help", status: .usage)
            }
            return 0
        } catch let error as CommandError {
            FileHandle.standardError.write(Data("jet: \(error.message)\n".utf8))
            return error.status.rawValue
        } catch {
            FileHandle.standardError.write(Data("jet: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private static func existing(_ arguments: inout Arguments) throws -> String {
        guard let name = arguments.next() else { throw CommandError("which gbox?", status: .usage) }
        guard Boxes.isName(name), FileManager.default.fileExists(atPath: folder(name).path) else {
            throw CommandError("there is no gbox \(name); see jet gbox")
        }
        return name
    }

    private static func read(_ name: String) throws -> GBoxConfig {
        try JSONDecoder().decode(GBoxConfig.self, from: Data(contentsOf: folder(name).appendingPathComponent("config.json")))
    }

    private static func write(_ config: GBoxConfig, _ name: String) throws {
        try JSONEncoder().encode(config).write(to: folder(name).appendingPathComponent("config.json"), options: .atomic)
    }

    /// Who has it: a lock is held for as long as it runs.
    enum Holder { case window(pid_t), pane }

    static func running(_ name: String) -> Holder? {
        let path = folder(name).appendingPathComponent("lock").path
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { flock(fd, LOCK_UN); return nil }
        let words = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        // A pane's is Jet's own process, which mustn't be signalled.
        return words == "pane" ? .pane : pid_t(words).map { .window($0) }
    }

    private static func list(json: Bool) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter(Boxes.isName).sorted()
        let entries: [[String: Any]] = names.compactMap { name in
            guard let config = try? read(name) else { return nil }
            var entry: [String: Any] = ["name": name, "running": running(name) != nil, "cpus": config.cpus, "memory": config.memory]
            entry["iso"] = config.iso
            entry["folder"] = config.folder
            return entry
        }
        if json {
            let data = (try? JSONSerialization.data(withJSONObject: entries, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("[]".utf8)
            print(String(decoding: data, as: UTF8.self))
        } else if !entries.isEmpty {
            print(entries.map { entry in
                [entry["name"] as? String, entry["running"] as? Bool == true ? "running" : "stopped",
                 (entry["iso"] as? String).map { "installer: " + ($0 as NSString).lastPathComponent }].compactMap { $0 }.joined(separator: "  ")
            }.joined(separator: "\n"))
        }
    }

    private static func number(_ arguments: inout Arguments, _ option: String, _ usual: Int, in range: ClosedRange<Int>) throws -> Int {
        guard let text = try arguments.option(option) else { return min(max(usual, range.lowerBound), range.upperBound) }
        guard let number = Int(text), range.contains(number) else {
            throw CommandError("\(option) takes \(range.lowerBound) to \(range.upperBound)", status: .usage)
        }
        return number
    }

    /// Where a path typed here leads.
    private static func path(_ text: String) throws -> String {
        let url = URL(fileURLWithPath: (text as NSString).expandingTildeInPath,
                      relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { throw CommandError("there is nothing at \(url.path)") }
        return url.path
    }

    private static func new(_ arguments: inout Arguments) throws {
        let iso = try arguments.option("--iso").map(path)
        let shared = try arguments.option("--folder").map(path)
        let window = arguments.flag("--window")
        let cpus = try number(&arguments, "--cpus", 6, in: 1...ProcessInfo.processInfo.activeProcessorCount)
        let memory = try number(&arguments, "--memory", 8192, in: 1024...Int(ProcessInfo.processInfo.physicalMemory >> 20) * 3 / 4)
        let disk = try number(&arguments, "--disk", 64, in: 8...1024)
        guard let name = arguments.next() else { throw CommandError("what is it to be called?", status: .usage) }
        try arguments.finish()
        try make(name, iso: iso, cpus: cpus, memory: memory, disk: disk, folder: shared)
        try start(name, window: window)
    }

    /// A new one: an empty disk, and the installer to start from.
    static func make(_ name: String, iso: String?, cpus: Int, memory: Int, disk: Int, folder shared: String?) throws {
        guard Boxes.isName(name) else { throw CommandError("'\(name)' isn't a box name: lower case, digits and dashes", status: .usage) }
        guard let iso else { throw CommandError("say what to install from: --iso debian.iso", status: .usage) }
        #if arch(arm64)
        // An Intel installer would only show a blank screen.
        if ["amd64", "x86_64", "i386"].contains(where: (iso as NSString).lastPathComponent.lowercased().contains) {
            throw CommandError("that installer is for Intel; this Mac needs an arm64 one")
        }
        #endif
        guard !FileManager.default.fileExists(atPath: folder(name).path) else {
            throw CommandError("there is a gbox \(name) already; start it with jet gbox start \(name)")
        }
        try FileManager.default.createDirectory(at: folder(name), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Empty space takes none of the Mac's until something is written there.
        let image = folder(name).appendingPathComponent("disk.img").path
        let fd = open(image, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0, ftruncate(fd, off_t(disk) << 30) == 0 else { throw CommandError("couldn't make its disk") }
        close(fd)
        try write(GBoxConfig(cpus: cpus, memory: memory, iso: iso, folder: shared), name)
    }

    /// Put it to the Jet that is running.
    private static func ask(_ words: [String]) throws {
        guard let response = Client.ask(words) else { throw CommandError("Jet didn't answer") }
        if let error = response.error { throw CommandError(error) }
    }

    private static func start(_ name: String, window: Bool) throws {
        switch running(name) {
        case .window(let pid):
            kill(pid, SIGUSR1)
            return print("\(name) is running in its window")
        case .pane:
            try ask(["gbox", "open", name])
            return print(name)
        case nil: break
        }
        if !window, Client.ask(["status"]) != nil {
            try ask(["gbox", "open", name])
            return print(name)
        }
        guard let helper = Boxes.helper else { throw CommandError("this Jet has no whir-box helper") }
        let log = folder(name).appendingPathComponent("log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: helper)
        process.arguments = ["desktop", "--name", name, "--dir", folder(name).path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = try FileHandle(forWritingTo: log)
        process.standardError = process.standardOutput
        try process.run()
        // Long enough for a mistake in how it is made to show.
        usleep(2_000_000)
        if !process.isRunning {
            let said = (try? String(contentsOf: log, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw CommandError("\(name) didn't start: \(said)")
        }
        print(name)
    }
}
