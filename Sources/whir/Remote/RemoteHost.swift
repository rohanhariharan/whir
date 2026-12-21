import Foundation

/// Another computer, by the name ssh knows it by.
struct RemoteHost: Equatable {
    var name: String
    var address: String?
    var user: String?
    var port: Int?

    /// What may be handed to ssh as a computer. Not something it would take for
    /// an option, and nothing a shell would act on.
    static func isName(_ name: String) -> Bool { name.wholeMatch(of: #/[A-Za-z0-9_]([A-Za-z0-9._:-]{0,252})/#) != nil }
    static func isUser(_ name: String) -> Bool { name.wholeMatch(of: #/[A-Za-z0-9_][A-Za-z0-9._-]{0,63}/#) != nil }

    /// `name`, `user@name` or `user@name:port`, as you would type it.
    init?(destination: String) {
        var rest = destination[...]
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at])
            rest = rest[rest.index(after: at)...]
        }
        // With more than one colon it is an address, and not a port.
        let parts = rest.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2 {
            guard let number = Int(parts[1]) else { return nil }
            (port, rest) = (number, parts[0])
        }
        name = String(rest)
        guard isSafe else { return nil }
    }

    init(name: String, address: String? = nil, user: String? = nil, port: Int? = nil) {
        (self.name, self.address, self.user, self.port) = (name, address, user, port)
    }

    /// The same again, to show or to write down.
    var destination: String { (user.map { $0 + "@" } ?? "") + name + (port.map { ":\($0)" } ?? "") }

    private var isSafe: Bool { Self.isName(name) && user.map(Self.isUser) ?? true && port.map((1...65535).contains) ?? true }

    // MARK: - The ones you have

    /// Tests bring their own.
    private static let testConfig = ProcessInfo.processInfo.environment["WHIR_SSH_CONFIG"]

    /// Those named in `~/.ssh/config`, in its order. Patterns are rules about
    /// computers and not computers, so they are left out.
    static func known(in config: URL = URL(fileURLWithPath: testConfig ?? NSHomeDirectory() + "/.ssh/config")) -> [RemoteHost] {
        var hosts: [RemoteHost] = []
        read(config, depth: 0, into: &hosts)
        return hosts
    }

    private static func read(_ file: URL, depth: Int, into hosts: inout [RemoteHost]) {
        guard depth < 8, let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        // The hosts the lines that follow are about.
        var current: [Int] = []
        for line in text.components(separatedBy: .newlines) {
            var words = words(in: line)
            guard words.count > 1 else { continue }
            let key = words.removeFirst().lowercased()
            switch key {
            case "host":
                current = words.filter(isName).map { name in
                    // Said twice, the first one counts, as it does for ssh.
                    if let index = hosts.firstIndex(where: { $0.name == name }) { return index }
                    hosts.append(RemoteHost(name: name))
                    return hosts.count - 1
                }
            case "match": current = []
            case "hostname": for index in current where hosts[index].address == nil { hosts[index].address = words[0] }
            case "user": for index in current where hosts[index].user == nil { hosts[index].user = words[0] }
            case "port": for index in current where hosts[index].port == nil { hosts[index].port = Int(words[0]) }
            case "include": for word in words { for file in files(word) { read(file, depth: depth + 1, into: &hosts) } }
            default: break
            }
        }
    }

    /// `Key value`, `Key=value`, and quotes around anything with a space.
    private static func words(in line: String) -> [String] {
        var words: [String] = [], word = "", isQuoted = false, hasKey = false
        func end() { if !word.isEmpty { words.append(word); word = ""; hasKey = true } }
        for character in line {
            if character == "\"" { isQuoted.toggle() }
            else if isQuoted { word.append(character) }
            else if character == "#", word.isEmpty { break }
            else if character.isWhitespace || character == "=" && (!hasKey || words.count == 1 && word.isEmpty) { end() }
            else { word.append(character) }
        }
        end()
        return words
    }

    private static func files(_ pattern: String) -> [URL] {
        var path = (pattern as NSString).expandingTildeInPath
        if !path.hasPrefix("/") { path = NSHomeDirectory() + "/.ssh/" + path }
        var found = glob_t()
        defer { globfree(&found) }
        guard glob(path, 0, nil, &found) == 0 else { return [] }
        return (0..<Int(found.gl_pathc)).compactMap { found.gl_pathv[$0].map { URL(fileURLWithPath: String(cString: $0)) } }
    }

    // MARK: - Asking ssh for things

    static let program = "/usr/bin/ssh"

    /// One connection that everything to a computer goes through, so you sign in
    /// once. The socket is named by a hash, since its path has to be short.
    private func connection(shared: Bool = true) -> [String] {
        // Notice within a minute that the other end has gone.
        // A box has a config of its own, with its address and keys.
        let config = Boxes.sshConfig(for: name) ?? Self.testConfig
        let alive = (config.map { ["-F", $0] } ?? []) + ["-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3"]
        let folder = NSHomeDirectory() + "/.whir/ssh"
        // The hash, and what ssh adds while it makes the socket.
        guard shared, folder.utf8.count + 60 < 104 else { return alive }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return alive + ["-o", "ControlMaster=auto", "-o", "ControlPersist=60", "-o", "ControlPath=\(folder)/%C"]
    }

    /// Who and where, after everything else.
    private var target: [String] { (user.map { ["-l", $0] } ?? []) + (port.map { ["-p", String($0)] } ?? []) + ["--", name] }

    /// What to give ssh to run `command` there, or a login shell with none. Nil
    /// for a name that isn't safe to pass on.
    ///
    /// A shared connection loses what a computer says as it refuses a terminal.
    /// Those for git always do, and what they say is the greeting.
    func arguments(running command: [String] = [], terminal: Bool, shared: Bool = true) -> [String]? {
        guard isSafe else { return nil }
        // ssh joins words with spaces for a shell over there to take apart.
        let line = command.map(TerminalView.quoted).joined(separator: " ")
        // Without a command ssh asks for a terminal anyway. Told to, it would hang
        // up on a computer that refuses, before hearing why.
        let way = !terminal ? ["-T"] : line.isEmpty ? [] : ["-t"]
        return connection(shared: shared && user != "git") + way + target + (line.isEmpty ? [] : [line])
    }

    /// What to give ssh to run `command` there out of sight, on the connection
    /// the computer's panes share. It never asks you anything.
    func arguments(asking command: [String]) -> [String]? {
        guard isSafe, user != "git", !command.isEmpty else { return nil }
        let line = command.map(TerminalView.quoted).joined(separator: " ")
        return connection() + ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8"] + target + [line]
    }

    /// The same for a shell in tmux, if the computer has that. Nil for one that
    /// only answers git, too.
    func arguments(session: String, cols: Int, rows: Int, ending: [String]) -> [String]? {
        guard isSafe, user != "git", let script = TmuxLink.script(session: session, cols: cols, rows: rows, ending: ending) else { return nil }
        return connection() + ["-t"] + target + [script]
    }

    /// The same, to type in a pane.
    func commandLine(running command: [String] = []) -> String? {
        arguments(running: command, terminal: true).map { (["ssh"] + $0).map(TerminalView.quoted).joined(separator: " ") }
    }

    /// Bring a socket over there to a path here. A keeper's is one, which is how
    /// a pane could go back to a shell on another computer.
    func arguments(bringing remote: String, to local: String) -> [String]? {
        // A colon is what separates the two.
        guard isSafe, ![remote, local].contains(where: { $0.contains(":") || !$0.hasPrefix("/") }) else { return nil }
        return connection() + ["-N", "-T", "-o", "ExitOnForwardFailure=yes", "-o", "StreamLocalBindMask=0177", "-L", "\(local):\(remote)"] + target
    }

    /// Bring a port over there to one here, on both kinds of loopback address,
    /// as `localhost` means either.
    func arguments(forwarding remote: Int, to local: Int) -> [String]? {
        guard isSafe, user != "git", (1...65535).contains(remote), (1...65535).contains(local) else { return nil }
        return connection() + ["-N", "-T", "-o", "ExitOnForwardFailure=yes", "-L", "localhost:\(local):localhost:\(remote)"] + target
    }

    /// Ask the shared connection to stop doing that.
    func arguments(cancelling remote: Int, to local: Int) -> [String]? {
        guard isSafe else { return nil }
        return connection() + ["-O", "cancel", "-L", "localhost:\(local):localhost:\(remote)"] + target
    }

    struct Machine: Equatable {
        /// As `uname` puts them, such as Darwin and arm64.
        var system: String
        var processor: String
        /// Where whir is, if it is there.
        var whir: String?
    }

    /// Ask what is at the other end. It never asks you anything: a computer that
    /// wants a password, or that you haven't met, is an error instead.
    func look() async throws -> Machine {
        guard isSafe else { throw CommandError("\(self.name) isn't a name ssh can use") }
        let options = connection() + ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8"] + target
        let output = await Tool(url: URL(fileURLWithPath: Self.program)).run(options + ["uname -s; uname -m; command -v whir || true"], in: NSHomeDirectory(), limit: 64 << 10, timeout: 20)
        guard output.status == 0, let machine = Self.machine(from: output.text) else {
            throw CommandError(output.error.isEmpty ? "\(name) gave an answer Whir doesn't understand" : output.error)
        }
        return machine
    }

    /// The last lines, since a login may print a greeting before them.
    static func machine(from text: String) -> Machine? {
        var lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let whir = lines.last.flatMap { $0.hasPrefix("/") ? $0 : nil }
        if whir != nil { lines.removeLast() }
        guard lines.count >= 2 else { return nil }
        return Machine(system: lines[lines.count - 2], processor: lines[lines.count - 1], whir: whir)
    }
}
