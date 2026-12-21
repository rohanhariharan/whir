import Darwin
import Foundation

/// `whir box …`. It runs here, in the command, and needs no window: a box is a
/// program of its own.
enum BoxCommand {
    static let help = """
    whir box                               the boxes there are, and which are running
    whir box new [name] [--folder dir]     a Linux VM with that folder inside, at the same
                                           path; by default the folder you are in
          --cpus n  --memory mb            as Settings says unless you say: 4 and 2048
          --kernel id                      which Linux kernel; see whir box kernels
    whir box start <name>                  start one again, with the folder it had
    whir box stop <name>                   its disk stays, for next time
    whir box rm <name>                     stop it and throw away its disk; the folder stays
    whir box ssh <name> [-- command]       a shell in it, or run one command
    whir split --box <name> [-- command]   a pane in it
    whir worktree new <branch> --box [-- command]
                                           a worktree, with a box for it, and a pane on the box

    whir box kernels                       the kernels boxes can use, and which is for new boxes
    whir box kernels get <id>              download one
    whir box kernels use <id>              new boxes start with it; boxes keep the one they had
    whir box kernels add <file>            a kernel of your own: uncompressed arm64, like Kata's
    whir box kernels rm <id>               once no box uses it

    Claude Code, OpenCode and Codex are in every box. Each has one sign-in that
    all boxes share: sign in once, in any box.

    Nothing outside the folder is in a box: not your home folder, keys or other
    projects. Boxes need Apple silicon and macOS 26.
    """

    static func run(_ words: [String], json: Bool) -> Int32 {
        var arguments = Arguments(words)
        do {
            switch arguments.next() {
            case nil, "list": try arguments.finish(); return list(json: json)
            case "new": return try new(&arguments, json: json)
            case "start": return try start(&arguments, json: json)
            case "stop":
                let name = try boxName(&arguments)
                try arguments.finish()
                guard Boxes.stop(name) else { throw CommandError("box \(name) isn't running") }
                return 0
            case "rm", "remove":
                let name = try boxName(&arguments)
                try arguments.finish()
                try Boxes.remove(name)
                return 0
            case "ssh": return try ssh(&arguments)
            case "kernels", "kernel": return try kernels(&arguments, json: json)
            case "help": print(help); return 0
            case let word?: throw CommandError("there is no 'box \(word)'; see whir box help", status: .usage)
            }
        } catch let error as CommandError {
            FileHandle.standardError.write(Data("whir: \(error.message)\n".utf8))
            return error.status.rawValue
        } catch {
            FileHandle.standardError.write(Data("whir: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private static func boxName(_ arguments: inout Arguments) throws -> String {
        guard let name = arguments.next() else { throw CommandError("which box?", status: .usage) }
        guard Boxes.isName(name) else { throw CommandError("'\(name)' isn't a box name: lower case, digits and dashes", status: .usage) }
        return name
    }

    private static func say(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    private static func list(json: Bool) -> Int32 {
        let running = Dictionary(uniqueKeysWithValues: Boxes.running().map { ($0.name, $0) })
        var lines: [String] = [], entries: [[String: Any]] = []
        for name in Boxes.all() {
            let folder = running[name]?.folder ?? (try? String(contentsOf: Boxes.folder(of: name).appendingPathComponent("folder"), encoding: .utf8)) ?? ""
            var entry: [String: Any] = ["name": name, "folder": folder, "running": running[name] != nil]
            var words = [name, (folder as NSString).abbreviatingWithTildeInPath]
            if let box = running[name] {
                entry["address"] = box.address
                entry["memory"] = box.memory
                if let used = box.used { entry["used"] = used }
                entry["started"] = box.started.timeIntervalSince1970
                words += [box.address ?? "starting", memory(box), Elapsed.text(Date().timeIntervalSince(box.started))]
            } else {
                words.append("stopped")
            }
            entries.append(entry)
            lines.append(words.joined(separator: "  "))
        }
        if json {
            let data = (try? JSONSerialization.data(withJSONObject: entries, options: [.sortedKeys])) ?? Data("[]".utf8)
            print(String(decoding: data, as: UTF8.self))
        } else if !lines.isEmpty {
            print(lines.joined(separator: "\n"))
        }
        return 0
    }

    static func memory(_ box: Boxes.Box) -> String {
        let given = "\(box.memory) MB"
        guard let used = box.used else { return given }
        return "\(used >> 20) of \(given)"
    }

    private static func new(_ arguments: inout Arguments, json: Bool) throws -> Int32 {
        var settings = Boxes.Settings()
        let folderOption = try arguments.option("--folder")
        if let cpus = try arguments.option("--cpus") {
            guard let number = Int(cpus), (1...ProcessInfo.processInfo.activeProcessorCount).contains(number) else {
                throw CommandError("--cpus takes 1 to \(ProcessInfo.processInfo.activeProcessorCount)", status: .usage)
            }
            settings.cpus = number
        }
        if let memory = try arguments.option("--memory") {
            let most = Int(ProcessInfo.processInfo.physicalMemory >> 20) / 2
            guard let number = Int(memory), (512...most).contains(number) else {
                throw CommandError("--memory takes 512 to \(most), in MB", status: .usage)
            }
            settings.memory = number
        }
        if let kernel = try arguments.option("--kernel") {
            guard Kernels.isInstalled(kernel) || Kernels.known.contains(where: { $0.id == kernel }) else {
                throw CommandError("there is no kernel \(kernel); see whir box kernels", status: .usage)
            }
            settings.kernel = kernel
        }
        let given = arguments.next()
        try arguments.finish()

        // The real path, as Linux will see it: Foundation would turn
        // /private/tmp into /tmp, which is only a link on a Mac.
        let typed = URL(fileURLWithPath: folderOption ?? FileManager.default.currentDirectoryPath,
                        relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)).standardizedFileURL.path
        guard let real = realpath(typed, nil) else { throw CommandError("there is no folder at \(typed)") }
        let path = String(cString: real)
        free(real)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
            throw CommandError("there is no folder at \(path)")
        }
        guard path != NSHomeDirectory(), path != "/" else {
            throw CommandError("a box gets one project folder, not \(path == "/" ? "the whole disk" : "your home folder")")
        }
        let name: String
        if let given {
            guard Boxes.isName(given) else { throw CommandError("'\(given)' isn't a box name: lower case, digits and dashes", status: .usage) }
            guard !Boxes.all().contains(given) else { throw CommandError("there is a box \(given) already; start it with whir box start \(given)") }
            name = given
        } else {
            name = freeName(for: path)
        }
        return try started(Boxes.start(name, folder: path, settings: settings, say: say), json: json)
    }

    private static func start(_ arguments: inout Arguments, json: Bool) throws -> Int32 {
        let name = try boxName(&arguments)
        try arguments.finish()
        guard let folder = try? String(contentsOf: Boxes.folder(of: name).appendingPathComponent("folder"), encoding: .utf8) else {
            throw CommandError("there is no box \(name); make one with whir box new \(name)")
        }
        return try started(Boxes.start(name, folder: folder, say: say), json: json)
    }

    private static func started(_ box: Boxes.Box, json: Bool) -> Int32 {
        if json {
            let entry: [String: Any] = ["name": box.name, "folder": box.folder, "address": box.address ?? "", "memory": box.memory]
            let data = (try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])) ?? Data()
            print(String(decoding: data, as: UTF8.self))
        } else {
            print(box.name)
        }
        return 0
    }

    private static func kernels(_ arguments: inout Arguments, json: Bool) throws -> Int32 {
        switch arguments.next() {
        case nil, "list":
            try arguments.finish()
            let installed = Kernels.installed(), chosen = Kernels.chosen
            var rows: [(id: String, name: String, linux: String, state: String)] = []
            for known in Kernels.known {
                let here = installed.contains { $0.id == known.id }
                rows.append((known.id, known.name, "Linux \(known.linux)", here ? "here" : "\(known.size >> 20) MB to download"))
            }
            for own in installed where !own.isKnown { rows.append((own.id, own.name, own.detail, "here")) }
            if json {
                let entries = rows.map { ["id": $0.id, "name": $0.name, "linux": $0.linux, "here": $0.state == "here", "new boxes": $0.id == chosen] as [String: Any] }
                let data = (try? JSONSerialization.data(withJSONObject: entries, options: [.sortedKeys])) ?? Data()
                print(String(decoding: data, as: UTF8.self))
            } else {
                print(rows.map { [$0.id, $0.name, $0.linux, $0.state, $0.id == chosen ? "(new boxes)" : ""].filter { !$0.isEmpty }.joined(separator: "  ") }.joined(separator: "\n"))
            }
            return 0
        case "get":
            let id = try arguments.next("kernel")
            try arguments.finish()
            guard let known = Kernels.known.first(where: { $0.id == id }) else { throw CommandError("there is no kernel \(id) to download; see whir box kernels") }
            guard !Kernels.isInstalled(id) else { return 0 }
            say("Downloading \(known.name), \(known.size >> 20) MB…")
            try Kernels.download(known, progress: { _ in })
            return 0
        case "use":
            let id = try arguments.next("kernel")
            try arguments.finish()
            guard Kernels.isInstalled(id) || Kernels.known.contains(where: { $0.id == id }) else { throw CommandError("there is no kernel \(id); see whir box kernels") }
            Preferences.boxKernel = id
            return 0
        case "add":
            let path = try arguments.next("file")
            try arguments.finish()
            print(try Kernels.add(URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))))
            return 0
        case "rm", "remove":
            let id = try arguments.next("kernel")
            try arguments.finish()
            guard Kernels.isInstalled(id) else { throw CommandError("kernel \(id) isn't here") }
            try Kernels.remove(id)
            if Preferences.boxKernel == id { Preferences.boxKernel = nil }
            return 0
        case let word?:
            throw CommandError("there is no 'box kernels \(word)'; see whir box help", status: .usage)
        }
    }

    private static func freeName(for folder: String) -> String {
        Boxes.freeName(from: (folder as NSString).lastPathComponent)
    }

    /// ssh into it, in place of this process.
    private static func ssh(_ arguments: inout Arguments) throws -> Int32 {
        let name = try boxName(&arguments)
        let given = arguments.command()
        try arguments.finish()
        guard let box = Boxes.state(of: name) else { throw CommandError("box \(name) isn't running; start it with whir box start \(name)") }
        // In its folder, as its panes are.
        let start = "cd " + TerminalView.quoted(box.folder) + " && "
        let command = ["sh", "-c", start + (given ?? "exec bash -l")]
        guard let words = Boxes.host(name).arguments(running: command, terminal: isatty(0) == 1 && isatty(1) == 1, shared: false) else {
            throw CommandError("couldn't reach box \(name)")
        }
        let all = ([RemoteHost.program] + words).map { strdup($0) } + [nil]
        execv(RemoteHost.program, all)
        throw CommandError("couldn't run ssh")
    }
}
