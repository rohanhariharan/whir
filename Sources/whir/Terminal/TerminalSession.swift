import Darwin
import Foundation

/// The window's end of one terminal. The shell itself belongs to a keeper, a
/// process of its own, so this only moves bytes: it knows nothing about screens
/// or drawing.
final class TerminalSession {
    private(set) var pid: pid_t = 0
    /// The shell we started, for the tab title when nothing else is running.
    private(set) var shellName = "shell"
    /// What finds this shell again after the app has been away.
    private(set) var name: String?
    private let queue = DispatchQueue(label: "dev.ptype.whir.pty")
    private let writes = DispatchQueue(label: "dev.ptype.whir.pty.write")
    private var fd: Int32 = -1
    private var running = false
    /// The shell was here and has gone.
    private(set) var isOver = false
    /// What runs is on another computer, where only ssh can see it.
    var isRemote = false
    /// Once the other computer has said what the shell is in.
    private(set) var place = TmuxLink.Place.nowhere
    var onBegin: (() -> Void)?
    /// How many shells this has had: one on another computer can be connected again.
    private var turn = 0
    private var size = Resize(cols: 80, rows: 24, cellWidth: 0, cellHeight: 0)

    // All called on the main queue.
    var onOutput: ((ArraySlice<UInt8>) -> Void)?
    /// The shell is there. One that was already running sends its screen next.
    var onState: ((KeeperState) -> Void)?
    /// How programs in here want to be started again.
    var onResumes: (([Resume]) -> Void)?
    /// The screen as it was left. Answer false if it makes no sense.
    var onScreen: ((ArraySlice<UInt8>) -> Bool)?
    /// The same as escape sequences, for a terminal that starts empty.
    var onPlainScreen: ((ArraySlice<UInt8>) -> Void)?
    /// Once, when the shell exits on its own. Not called after `terminate()`.
    var onExit: ((_ status: Int32, _ uptime: TimeInterval) -> Void)?
    /// The shell couldn't be started, or its keeper is gone.
    var onLost: ((_ hadStarted: Bool) -> Void)?

    private static let language: String = {
        let locale = Locale.current
        let name = [locale.language.languageCode?.identifier, locale.region?.identifier].compactMap { $0 }.joined(separator: "_")
        return FileManager.default.fileExists(atPath: "/usr/share/locale/\(name).UTF-8") ? "\(name).UTF-8" : "en_US.UTF-8"
    }()

    private static let loginShell: String = {
        guard let shell = getpwuid(getuid())?.pointee.pw_shell, shell.pointee != 0 else { return "/bin/zsh" }
        return String(cString: shell)
    }()

    /// The shell panes run.
    static var shell: String { ProcessInfo.processInfo.environment["SHELL"] ?? loginShell }

    /// This program, found by asking the system: the app may have been moved or
    /// renamed since it was opened.
    private static var executable: String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(getpid(), &path, UInt32(path.count)) > 0 ? String(cString: path) : Bundle.main.executablePath
    }

    // MARK: - Starting

    func start(_ size: Resize, program: String? = nil, directory: String? = nil, host: RemoteHost? = nil, far: (session: String, ending: [String])? = nil, shared: Bool = true, variables extra: [String: String] = [:], log: String? = nil) {
        self.size = size
        let linked = far.flatMap { host?.arguments(session: $0.session, cols: size.cols, rows: size.rows, ending: $0.ending) }
        let remote = linked ?? host?.arguments(terminal: true, shared: shared)
        if host != nil, remote == nil { return lost() }
        // A new terminal is a new session: markers from whatever process
        // launched the app must not make the shell think it is inside one.
        var environment = ProcessInfo.processInfo.environment
        for marker in [
            "OPENCODE", "OPENCODE_TERMINAL", "OPENCODE_SESSION_ID",
            "AI_AGENT", "AGENT", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT",
            "CURSOR_TRACE_ID", "REX_AGENT",
        ] {
            environment[marker] = nil
        }
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "whir"

        // Opened from Finder, the app isn't told a language, and without one
        // programs take anything past plain English letters for noise.
        if ["LC_ALL", "LC_CTYPE", "LANG"].allSatisfy({ environment[$0]?.isEmpty ?? true }) {
            environment["LANG"] = Self.language
        }

        let shell = remote == nil ? program ?? Shells.preferred : RemoteHost.program
        let home = environment["HOME"] ?? NSHomeDirectory()
        environment["PWD"] = nil
        environment[ResumeReports.variable] = ResumeReports.newToken()
        // Ours goes last on the path, so it never hides anything of yours.
        let searchPath = [environment["PATH"], extra["PATH"]].compactMap { $0 }.joined(separator: ":")
        environment.merge(extra) { $1 }
        environment["PATH"] = searchPath
        let startup = remote == nil ? Shells.startup(for: shell) : (arguments: nil, environment: [:], marks: false)
        // Whir's zsh startup reads yours from where you keep it.
        if startup.environment["ZDOTDIR"] != nil { environment["WHIR_ZDOTDIR"] = environment["ZDOTDIR"] }
        environment.merge(startup.environment) { $1 }

        let name = Keeping.newName(), path = Keeping.path(of: name)
        guard let listener = Self.listen(at: path) else { return lost() }
        let began = Self.spawnKeeper(path: path, listener: listener, environment: environment)
        // The socket is open already, so there is nothing to wait for.
        let connected = began ? Control.connect(to: path) : nil
        close(listener)
        guard let connected else { unlink(path); return lost() }
        self.name = name
        connect(connected, Hello(
            cols: size.cols, rows: size.rows, cellWidth: size.cellWidth, cellHeight: size.cellHeight,
            keeps: Keeping.isOn, screenFormat: Keeping.screenFormat,
            shell: shell, arguments: remote ?? startup.arguments, isLinked: linked != nil, folders: [directory, home].compactMap { $0 },
            log: log, marksCommands: startup.marks
        ))
    }

    /// Go back to a shell that is still running.
    func resume(_ name: String, _ size: Resize) {
        self.size = size
        guard let fd = Control.connect(to: Keeping.path(of: name)) else { return lost() }
        self.name = name
        connect(fd, Hello(
            cols: size.cols, rows: size.rows, cellWidth: size.cellWidth, cellHeight: size.cellHeight,
            keeps: Keeping.isOn, screenFormat: Keeping.screenFormat
        ))
    }

    private static func listen(at path: String) -> Int32? {
        let folder = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Whoever can connect can type into the shell, so only you may look in.
        guard chmod(folder, 0o700) == 0 else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        guard case (var address, let length)? = Control.address(for: path) else { close(fd); return nil }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(fd, 16) == 0 else { close(fd); return nil }
        return fd
    }

    private static func spawnKeeper(path: String, listener: Int32, environment: [String: String]) -> Bool {
        guard let executable else { return false }
        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        for fd: Int32 in 0...2 { posix_spawn_file_actions_addopen(&files, fd, "/dev/null", O_RDWR, 0) }
        // Copied onto itself, it would still close when the keeper starts.
        if listener == Keeping.listener { posix_spawn_file_actions_addinherit_np(&files, listener) }
        else { posix_spawn_file_actions_adddup2(&files, listener, Keeping.listener) }

        // A session of its own, so nothing that ends the app reaches it, and no
        // open files or ignored signals for the shell to inherit.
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

        let arguments = [executable, Keeping.argument, path].map { strdup($0) } + [nil]
        let variables = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for string in arguments + variables { free(string) } }
        var keeper: pid_t = 0
        guard posix_spawn(&keeper, executable, &files, &attributes, arguments, variables) == 0 else { return false }

        // Someone has to notice when it ends, or it would linger as a zombie.
        let child = keeper
        let source = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: .global(qos: .utility))
        source.setEventHandler {
            var status: Int32 = 0
            while waitpid(child, &status, 0) == -1, errno == EINTR {}
            source.cancel()
        }
        source.resume()
        return true
    }

    // MARK: - Moving bytes

    private func connect(_ fd: Int32, _ hello: Hello) {
        self.fd = fd
        turn += 1
        pid = 0
        (running, isOver, place) = (true, false, .nowhere)
        send(Frame.make(.hello, json: hello))
        readLoop()
    }

    private func readLoop() {
        let fd = fd, turn = turn
        queue.async { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            var frames = FrameReader()
            while !frames.isBroken {
                let count = read(fd, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { break }
                frames.append(buffer[0..<count])
                while let (kind, payload) = frames.next() {
                    DispatchQueue.main.async { if self?.turn == turn { self?.receive(kind, payload) } }
                }
            }
            DispatchQueue.main.async {
                guard let self, self.running, self.turn == turn else { return }
                self.disconnect()
                self.lost()
            }
        }
    }

    private func receive(_ kind: FrameKind?, _ payload: ArraySlice<UInt8>) {
        guard running else { return }
        switch kind {
        case .output: onOutput?(payload)
        case .state:
            guard let state = try? JSONDecoder().decode(KeeperState.self, from: Data(payload)) else { return }
            pid = state.pid
            shellName = state.shellName
            place = state.place ?? .nowhere
            onState?(state)
        case .begun:
            place = payload.first.flatMap { TmuxLink.Place(rawValue: Int($0)) } ?? .shell
            onBegin?()
        case .resume: if let all = try? JSONDecoder().decode([Resume].self, from: Data(payload)) { onResumes?(all) }
        case .screen: if onScreen?(payload) == false { send(Frame.make(.plain)) }
        case .text: onPlainScreen?(payload)
        case .exited:
            disconnect()
            let exit = try? JSONDecoder().decode(ShellExit.self, from: Data(payload))
            onExit?(exit?.status ?? 0, exit?.uptime ?? 0)
        default: break
        }
    }

    private func lost() {
        let hadStarted = pid > 0
        DispatchQueue.main.async { [weak self] in self?.onLost?(hadStarted) }
    }

    private func disconnect() {
        running = false
        isOver = true
        guard fd >= 0 else { return }
        let fd = fd
        self.fd = -1
        // Wakes the read, and goes behind any write still under way, so a
        // number the system has handed out again never receives it.
        writes.async {
            shutdown(fd, SHUT_RDWR)
            self.queue.async { close(fd) }
        }
    }

    /// Writing waits when the program is slow to read, so a long paste must not
    /// hold up the app. One queue keeps everything in the order it was typed.
    private func send(_ bytes: [UInt8]) {
        guard fd >= 0 else { return }
        let fd = fd
        writes.async { _ = Control.write(Data(bytes), to: fd) }
    }

    func write(_ bytes: [UInt8]) {
        if !bytes.isEmpty { send(Frame.make(.input, bytes)) }
    }

    func write(_ text: String) { write(Array(text.utf8)) }

    func resize(_ size: Resize) {
        self.size = size
        send(Frame.make(.resize, json: size))
    }

    /// Whatever the agent finished has been looked at.
    func markSeen() { send(Frame.make(.seen)) }

    /// The keeper has a copy of the screen, which would bring it all back.
    func clear(keepingLine: Bool) { send(Frame.make(.clear, [keepingLine ? 1 : 0])) }

    // MARK: - The shell

    /// The program holding the terminal, or nil when the shell itself is in front.
    /// On another computer that can't be known, so it is always ssh.
    func foregroundProgram() -> String? { isRemote ? (running ? "ssh" : nil) : running ? Processes.foreground(of: pid) : nil }

    /// Signed in to another computer.
    var isConnected: Bool { running && isRemote && Processes.readsKeys(pid) }

    /// Its number, for looking up what it is doing.
    func foregroundID() -> pid_t? { running && !isRemote ? Processes.foregroundID(of: pid) : nil }

    /// Programs left running behind the shell.
    func backgroundPrograms() -> [String] { running && !isRemote ? Processes.background(of: pid) : [] }

    /// The shell's working directory, read from the kernel so it works without
    /// any shell integration.
    func workingDirectory() -> String? { running && !isRemote ? Processes.folder(of: pid) : nil }

    private static let endings = DispatchGroup()

    /// End the shell and everything in its terminal.
    func terminate() {
        guard running else { return }
        Self.endings.enter()
        send(Frame.make(.end))
        writes.async { Self.endings.leave() }
        disconnect()
    }

    /// Before the app goes, the shells it has ended must have heard about it.
    static func waitForEndings() { _ = endings.wait(timeout: .now() + 1) }

    deinit { terminate() }
}
