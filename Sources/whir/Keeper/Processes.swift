import Darwin
import Foundation

/// What the system knows about a shell, without asking the shell.
enum Processes {
    static func name(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard pid > 0, proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        var name = String(cString: buffer)
        // Claude Code's own file is called claude.exe, on a Mac too.
        if name.hasSuffix(".exe") { name.removeLast(4) }
        return name.isEmpty ? nil : name
    }

    /// The program in front in a shell's terminal. Nil when that is the shell.
    static func foreground(of shell: pid_t) -> String? {
        foregroundID(of: shell).flatMap(name)
    }

    /// The same, by number: the leader of the group that has the terminal.
    static func foregroundID(of shell: pid_t) -> pid_t? {
        guard let info = info(of: shell) else { return nil }
        let group = pid_t(bitPattern: info.e_tpgid)
        return group > 0 && group != shell ? group : nil
    }

    /// When a program started, to tell it from a later one given the same number.
    static func started(_ pid: pid_t) -> Date? {
        guard let info = info(of: pid) else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }

    private static func info(of pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    /// Both are yours, and in the same terminal.
    static func shareTerminal(_ one: pid_t, _ other: pid_t) -> Bool {
        guard let one = info(of: one), let other = info(of: other) else { return false }
        return one.e_tdev == other.e_tdev && one.pbi_uid == getuid()
    }

    /// The program reads keys one at a time. ssh does once you are signed in,
    /// and not while it asks for a password.
    static func readsKeys(_ pid: pid_t) -> Bool {
        guard let info = info(of: pid), let name = devname(dev_t(bitPattern: info.e_tdev), S_IFCHR) else { return false }
        let fd = open("/dev/" + String(cString: name), O_RDONLY | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var mode = termios()
        return tcgetattr(fd, &mode) == 0 && mode.c_lflag & tcflag_t(ICANON) == 0
    }

    static func folder(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.isEmpty ? nil : path
    }

    /// Programs a shell was told to run behind it, such as a server with `&`.
    /// Prompts keep helpers of their own there, which nobody would miss.
    static func background(of shell: pid_t) -> [String] {
        guard shell > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: 256)
        let count = proc_listchildpids(shell, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        let helpers = ["zsh", "bash", "sh", "fish", "gitstatusd"]
        return pids.prefix(max(0, Int(count))).compactMap(name).filter { name in
            !helpers.contains { name == $0 || name.hasPrefix($0 + "-") }
        }
    }
}
