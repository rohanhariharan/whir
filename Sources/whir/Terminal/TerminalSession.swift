import Darwin
import Foundation

/// One PTY and the process on the other end of it. The session knows nothing
/// about screens or drawing; it moves bytes and keeps the window size in sync.
final class TerminalSession {
    private(set) var master: Int32 = -1
    private(set) var pid: pid_t = 0
    /// The shell we started, for the tab title when nothing else is running.
    private(set) var shellName = "shell"
    private let queue = DispatchQueue(label: "dev.ptype.whir.pty")
    private var running = false

    /// Called on the main queue with a chunk of output.
    var onOutput: ((ArraySlice<UInt8>) -> Void)?
    /// Called on the main queue, once, when the shell exits on its own. The
    /// process is already reaped by then. Not called after `terminate()`.
    var onExit: ((_ status: Int32, _ uptime: TimeInterval) -> Void)?

    func start(cols: Int, rows: Int) {
        var window = winsize(
            ws_row: UInt16(max(1, rows)),
            ws_col: UInt16(max(1, cols)),
            ws_xpixel: 0,
            ws_ypixel: 0
        )
        var fd: Int32 = -1

        let child = forkpty(&fd, nil, nil, &window)
        if child == 0 {
            // Child: become the user's shell.
            // A new terminal is a new session: markers from whatever process
            // launched the app must not make the shell think it is inside one.
            for marker in [
                "OPENCODE", "OPENCODE_TERMINAL", "OPENCODE_SESSION_ID",
                "AI_AGENT", "AGENT", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT",
                "CURSOR_TRACE_ID", "REX_AGENT",
            ] {
                unsetenv(marker)
            }

            setenv("TERM", "xterm-256color", 1)
            setenv("COLORTERM", "truecolor", 1)
            setenv("TERM_PROGRAM", "whir", 1)
            if let home = ProcessInfo.processInfo.environment["HOME"] {
                _ = chdir(home)
            }
            let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
            let argv0 = strdup(shell)
            let argv1 = strdup("-l")
            var args: [UnsafeMutablePointer<CChar>?] = [argv0, argv1, nil]
            execvp(shell, &args)
            _exit(1)
        }

        guard child > 0 else { return }
        pid = child
        let path = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        shellName = (path as NSString).lastPathComponent
        master = fd
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        running = true
        readLoop()
        watchForExit(of: child)
    }

    /// Wait for the shell itself rather than for the pty to close: a job left
    /// in the background keeps the pty open long after `exit`.
    ///
    /// The wait leaves the process unreaped until the main queue has marked the
    /// session as finished, so `terminate()` can never signal a recycled pid.
    private func watchForExit(of child: pid_t) {
        let started = Date()
        Thread.detachNewThread { [weak self] in
            var info = siginfo_t()
            while waitid(P_PID, id_t(child), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}

            DispatchQueue.main.async {
                let session = self
                let wasRunning = session?.running ?? false
                session?.running = false

                var status: Int32 = 0
                while waitpid(child, &status, 0) == -1, errno == EINTR {}

                guard let session, wasRunning else { return }
                session.closeMaster()
                session.onExit?(status, Date().timeIntervalSince(started))
            }
        }
    }

    private func closeMaster() {
        guard master >= 0 else { return }
        close(master)
        master = -1
    }

    private func readLoop() {
        let fd = master
        queue.async { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            while true {
                let count = read(fd, &buffer, buffer.count)
                if count > 0 {
                    let chunk = ArraySlice(buffer[0..<count])
                    DispatchQueue.main.async { self?.onOutput?(chunk) }
                } else if count == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }

    func write(_ bytes: [UInt8]) {
        guard master >= 0, !bytes.isEmpty else { return }
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.write(master, base.advanced(by: offset), bytes.count - offset)
            }
            if n > 0 { offset += n } else if n < 0 && errno == EINTR { continue } else { break }
        }
    }

    func write(_ text: String) {
        write(Array(text.utf8))
    }

    func resize(cols: Int, rows: Int) {
        guard master >= 0 else { return }
        var window = winsize(
            ws_row: UInt16(max(1, rows)),
            ws_col: UInt16(max(1, cols)),
            ws_xpixel: 0,
            ws_ypixel: 0
        )
        _ = ioctl(master, TIOCSWINSZ, &window)
    }

    /// The program holding the terminal, or nil when the shell itself is in
    /// front. `tcgetpgrp` tells us who the pty belongs to; `proc_name` turns
    /// that into something we can map to an icon.
    func foregroundProgram() -> String? {
        guard master >= 0, pid > 0 else { return nil }
        let group = tcgetpgrp(master)
        guard group > 0, group != pid else { return nil }

        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(group, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let name = String(cString: buffer)
        return name.isEmpty ? nil : name
    }

    /// The shell's working directory, read from the kernel so it works without
    /// any shell integration.
    func workingDirectory() -> String? {
        guard running, pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.isEmpty ? nil : path
    }

    func terminate() {
        guard running, pid > 0 else { return }
        running = false
        kill(pid, SIGHUP)
        closeMaster()
    }

    deinit {
        terminate()
    }
}
