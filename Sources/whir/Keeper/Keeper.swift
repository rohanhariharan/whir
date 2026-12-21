import Darwin
import Foundation

/// The process behind one terminal. It holds the shell and an exact copy of the
/// screen, passes bytes to and fro while a window is there, and answers for it
/// when one isn't. It ends with its shell.
final class Keeper {
    private final class Connection {
        let fd: Int32
        var frames = FrameReader()
        var outgoing: [UInt8] = []
        var sent = 0
        var waiting: Int { outgoing.count - sent }
        init(fd: Int32) { self.fd = fd }
        deinit { close(fd) }

        func queue(_ bytes: [UInt8]) {
            if sent == outgoing.count { outgoing.removeAll(keepingCapacity: true); sent = 0 }
            outgoing.append(contentsOf: bytes)
        }
    }

    private let path: String
    private let listener: Int32
    /// Connected, but yet to say hello. Most only want to know we are here.
    private var strangers: [Connection] = []
    private var window: Connection?
    private var keeps = false

    private var master: Int32 = -1
    private var masterIsOpen = false
    private var pid: pid_t = 0
    private var shellName = "shell"
    /// It is ssh, and what runs is on another computer.
    private var isRemote = false
    private var link: TmuxLink?
    private var started = Date()
    /// Typed, but not yet taken by the program.
    private var input: [UInt8] = []
    private var inputSent = 0
    private var exitPipe: (read: Int32, write: Int32) = (-1, -1)

    private var screen: GhosttyVT?
    private var log: TaskLog?
    private var title: String?
    private var exitCode: Int32?
    private var commandEnded: Double?
    private var records = AgentRecords()
    private var reports = ProcessInfo.processInfo.environment[ResumeReports.variable].map(ResumeReports.init)

    /// With this much for the window still to take, the program waits.
    private static let full = 4 << 20

    static func run(path: String) -> Never {
        Keeper(path: path, listener: Keeping.listener).loop()
    }

    private init(path: String, listener: Int32) {
        self.path = path
        self.listener = listener
        // Whatever folder the app was in shouldn't be held for days.
        chdir("/")
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        _ = fcntl(listener, F_SETFL, O_NONBLOCK)
    }

    private func loop() -> Never {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            var polls = [pollfd(fd: listener, events: Int16(POLLIN), revents: 0)]
            func watch(_ fd: Int32, _ events: Int32) -> Int {
                polls.append(pollfd(fd: fd, events: Int16(events), revents: 0))
                return polls.count - 1
            }
            let exit = exitPipe.read >= 0 ? watch(exitPipe.read, POLLIN) : nil
            let shell = masterIsOpen ? watch(
                master, ((window?.waiting ?? 0) < Self.full ? POLLIN : 0) | (inputSent < input.count ? POLLOUT : 0)
            ) : nil
            let visitors = strangers.map { (connection: $0, index: watch($0.fd, POLLIN)) }
            let current = window.map { connection in
                // A program that isn't reading holds up more typing for it.
                (connection: connection, index: watch(connection.fd, (input.count - inputSent < Self.full ? POLLIN : 0) | (connection.waiting > 0 ? POLLOUT : 0)))
            }

            let ready = poll(&polls, nfds_t(polls.count), pid == 0 ? 10_000 : -1)
            if ready < 0, errno == EINTR { continue }
            // Started, and then the app was gone before it said anything.
            if ready == 0 { leave() }
            func happened(_ index: Int?, _ events: Int32) -> Bool {
                index.map { polls[$0].revents & Int16(events) != 0 } ?? false
            }

            if happened(shell, POLLIN | POLLHUP | POLLERR) { readShell(&buffer) }
            if happened(shell, POLLOUT) { writeShell() }
            if happened(exit, POLLIN) { shellExited(&buffer) }
            if let current, window === current.connection {
                if happened(current.index, POLLOUT), !send(current.connection) { lost() }
                else if happened(current.index, POLLIN | POLLHUP | POLLERR), !receive(current.connection, &buffer) { lost() }
            }
            for (connection, index) in visitors where happened(index, POLLIN | POLLHUP | POLLERR) {
                if !receive(connection, &buffer) { strangers.removeAll { $0 === connection } }
            }
            if happened(0, POLLIN) { accept() }
            // Nobody could ever reach us again.
            if happened(0, POLLNVAL | POLLERR), window == nil { end() }
        }
    }

    // MARK: - The window

    private func accept() {
        while true {
            let fd = Darwin.accept(listener, nil, nil)
            guard fd >= 0 else { return }
            // The socket's own permissions say this already.
            var user = uid_t.max, group = gid_t.max
            guard getpeereid(fd, &user, &group) == 0, user == getuid() else { close(fd); continue }
            var on: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)
            strangers.append(Connection(fd: fd))
        }
    }

    /// False once there is nobody on the other end.
    private func receive(_ connection: Connection, _ buffer: inout [UInt8]) -> Bool {
        let count = read(connection.fd, &buffer, buffer.count)
        if count < 0 { return errno == EINTR || errno == EAGAIN }
        guard count > 0 else { return false }
        connection.frames.append(buffer[0..<count])
        while let (kind, payload) = connection.frames.next() {
            if kind == .hello { greet(connection, payload) }
            else if connection === window { handle(kind, payload) }
        }
        return !connection.frames.isBroken
    }

    private func send(_ connection: Connection) -> Bool {
        while connection.waiting > 0 {
            let count = connection.outgoing.withUnsafeBytes {
                write(connection.fd, $0.baseAddress! + connection.sent, connection.waiting)
            }
            if count < 0 { return errno == EINTR || errno == EAGAIN }
            connection.sent += count
        }
        return true
    }

    private func lost() {
        window = nil
        if !keeps { end() }
    }

    private func greet(_ connection: Connection, _ payload: ArraySlice<UInt8>) {
        guard let hello = try? JSONDecoder().decode(Hello.self, from: Data(payload)) else { return }
        strangers.removeAll { $0 === connection }
        window = connection
        keeps = hello.keeps
        let size = Resize(cols: hello.cols, rows: hello.rows, cellWidth: hello.cellWidth, cellHeight: hello.cellHeight)

        let isFresh = pid == 0
        if isFresh { start(hello, size) } else { resize(size) }
        // Most shells never announce their prompt.
        if !isRemote, Processes.foreground(of: pid) == nil { records.programEnded() }
        connection.queue(Frame.make(.state, json: KeeperState(
            pid: pid, shellName: shellName, isFresh: isFresh, title: title,
            exitCode: exitCode, commandEnded: commandEnded, records: records, resumes: reports.map { Array($0.records.values) },
            commands: screen?.commands.compactMap(\.saved), isAtPrompt: screen?.isAtPrompt, folder: screen?.folder, place: link?.place
        )))
        if !isFresh {
            if hello.screenFormat == Keeping.screenFormat, let saved = screen?.save() {
                connection.queue(Frame.make(.screen, saved))
            } else {
                sendPlainScreen()
            }
        }
        if !send(connection) { lost() }
    }

    private func sendPlainScreen() {
        window?.queue(Frame.make(.text, screen?.sequences() ?? []))
    }

    private func handle(_ kind: FrameKind?, _ payload: ArraySlice<UInt8>) {
        switch kind {
        case .input: type(payload)
        case .resize:
            if let size = try? JSONDecoder().decode(Resize.self, from: Data(payload)) { resize(size) }
        case .seen: records.markSeen()
        case .plain: sendPlainScreen()
        case .clear: screen?.clear(keepingLine: payload.first == 1)
        case .end: end()
        default: break
        }
    }

    // MARK: - The shell

    private func start(_ hello: Hello, _ size: Resize) {
        let made = GhosttyVT(cols: size.cols, rows: size.rows)
        made?.keepUnfinishedInput()
        made?.resize(cols: size.cols, rows: size.rows, cellWidth: UInt32(clamping: size.cellWidth), cellHeight: UInt32(clamping: size.cellHeight))
        // The window has a terminal of its own that answers questions. Without
        // one it falls to this copy, or programs would wait for ever.
        made?.onWritePty = { [weak self] bytes in
            // tmux has answered already.
            if let self, self.window == nil, self.link?.place != .tmux { self.type(bytes) }
        }
        made?.onAgentReport = { [weak self] in self?.records.apply($0) }
        made?.onPrompt = { [weak self] in self?.records.programEnded() }
        made?.onTitle = { [weak self] in self?.title = $0 }
        made?.onCommandEnd = { [weak self] in
            self?.exitCode = $0
            self?.commandEnded = Date().timeIntervalSince1970
        }
        made?.onResumeReport = { [weak self] body in
            guard let self, self.reports?.read(body, shell: self.pid) == true, let records = self.reports?.records.values else { return }
            self.window?.queue(Frame.make(.resume, json: Array(records)))
        }
        made?.hearOwnSequences()
        screen = made
        if hello.isLinked == true {
            link = TmuxLink(
                cols: size.cols, rows: size.rows, print: { [weak self] in self?.heard($0[...]) }, write: { [weak self] in self?.send(toShell: $0) },
                begun: { [weak self] in self?.window?.queue(Frame.make(.begun, [UInt8($0.rawValue)])) }
            )
        }
        log = hello.log.flatMap { TaskLog(path: $0, isOpen: hello.marksCommands != true) }

        var window = Self.window(size)
        let command = hello.shell ?? "/bin/zsh"
        shellName = (command as NSString).lastPathComponent
        isRemote = hello.arguments != nil

        // Everything the child needs is made ready here: between fork and exec
        // it may do almost nothing.
        let shell = strdup(command)
        let folders = (hello.folders ?? []).map { strdup($0) }
        var arguments: [UnsafeMutablePointer<CChar>?] = ([command] + (hello.arguments ?? ["-l"])).map { strdup($0) } + [nil]
        let child = folders.withUnsafeBufferPointer { folders in
            arguments.withUnsafeMutableBufferPointer { arguments -> pid_t in
                let child = forkpty(&master, nil, nil, &window)
                if child == 0 {
                    // The folder may have been deleted since; home is next.
                    var index = 0
                    while index < folders.count, chdir(folders[index]!) != 0 { index += 1 }
                    execv(shell!, arguments.baseAddress!)
                    _exit(1)
                }
                return child
            }
        }
        for string in [shell] + folders + arguments { free(string) }
        guard child > 0 else { finish(ShellExit(status: 1, uptime: 0)) }

        pid = child
        started = Date()
        masterIsOpen = true
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(master, F_SETFL, O_NONBLOCK)
        watchForExit()
    }

    /// Wait for the shell itself rather than for the pty to close: a job left
    /// in the background keeps the pty open long after `exit`.
    private func watchForExit() {
        var ends: [Int32] = [-1, -1]
        pipe(&ends)
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        exitPipe = (ends[0], ends[1])
        let child = pid, out = ends[1]
        Thread.detachNewThread {
            var info = siginfo_t()
            while waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
            var byte: UInt8 = 1
            write(out, &byte, 1)
        }
    }

    private func readShell(_ buffer: inout [UInt8]) {
        let count = read(master, &buffer, buffer.count)
        if count > 0 {
            let bytes = buffer[0..<count]
            if let link { link.read(bytes) } else { heard(bytes) }
            // Now rather than after the next wait: this may be a key you typed.
            if let window, !send(window) { lost() }
        } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
            masterIsOpen = false
        }
    }

    private func heard(_ bytes: ArraySlice<UInt8>) {
        window?.queue(Frame.make(.output, bytes))
        screen?.write(bytes)
        log?.write(bytes)
    }

    private func type<Bytes: Collection>(_ bytes: Bytes) where Bytes.Element == UInt8 {
        if let link { link.type(bytes, isSignedIn: Processes.readsKeys(pid)) } else { send(toShell: bytes) }
    }

    private func send<Bytes: Collection>(toShell bytes: Bytes) where Bytes.Element == UInt8 {
        if inputSent == input.count { input.removeAll(keepingCapacity: true); inputSent = 0 }
        input.append(contentsOf: bytes)
        writeShell()
    }

    private func writeShell() {
        while masterIsOpen, inputSent < input.count {
            let count = input.withUnsafeBytes { write(master, $0.baseAddress! + inputSent, input.count - inputSent) }
            if count > 0 { inputSent += count } else if count < 0, errno == EINTR { continue } else { return }
        }
    }

    /// Programs that show images work out the size of a cell from the pixels.
    private static func window(_ size: Resize) -> winsize {
        let cols = max(1, size.cols), rows = max(1, size.rows)
        return winsize(
            ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: cols),
            ws_xpixel: UInt16(clamping: cols * size.cellWidth), ws_ypixel: UInt16(clamping: rows * size.cellHeight)
        )
    }

    private func resize(_ size: Resize) {
        guard size.cols > 0, size.rows > 0 else { return }
        screen?.resize(
            cols: size.cols, rows: size.rows,
            cellWidth: UInt32(clamping: size.cellWidth), cellHeight: UInt32(clamping: size.cellHeight)
        )
        var window = Self.window(size)
        if masterIsOpen { _ = ioctl(master, TIOCSWINSZ, &window) }
        link?.resize(cols: size.cols, rows: size.rows)
    }

    // MARK: - Ending

    private func shellExited(_ buffer: inout [UInt8]) {
        // Its last words may still be on the way.
        for _ in 0..<256 where masterIsOpen {
            let count = read(master, &buffer, buffer.count)
            guard count > 0 else { break }
            if let link { link.read(buffer[0..<count]) } else { heard(buffer[0..<count]) }
        }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1, errno == EINTR {}
        finish(ShellExit(status: status, uptime: Date().timeIntervalSince(started)))
    }

    private func finish(_ exit: ShellExit) -> Never {
        if let window {
            window.queue(Frame.make(.exited, json: exit))
            _ = fcntl(window.fd, F_SETFL, 0)
            var patience = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(window.fd, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
            _ = send(window)
        }
        leave()
    }

    /// Closing the terminal tells everything in it to stop.
    private func end() -> Never {
        if pid > 0, link?.end() == true { waitForShell() }
        // Not reaped yet, even if it has exited, so this number is still its own.
        if pid > 0 { kill(pid, SIGHUP) }
        if master >= 0 { close(master) }
        leave()
    }

    /// A moment for word to reach the other computer. ssh goes by itself then.
    private func waitForShell() {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let patience = Date().addingTimeInterval(2)
        while masterIsOpen, Date() < patience {
            var polls = [
                pollfd(fd: exitPipe.read, events: Int16(POLLIN), revents: 0),
                pollfd(fd: master, events: Int16(POLLIN | (inputSent < input.count ? POLLOUT : 0)), revents: 0),
            ]
            guard poll(&polls, 2, 100) >= 0 || errno == EINTR else { return }
            if polls[0].revents != 0 { return }
            if polls[1].revents & Int16(POLLOUT) != 0 { writeShell() }
            if polls[1].revents & Int16(POLLIN | POLLHUP | POLLERR) != 0, read(master, &buffer, buffer.count) <= 0, errno != EAGAIN { return }
        }
    }

    private func leave() -> Never {
        log?.finish()
        unlink(path)
        exit(0)
    }
}
