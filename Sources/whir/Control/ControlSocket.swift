import Darwin
import Foundation

/// A unix socket in Application Support: the app listens, `jet <command>`
/// speaks. One binary, two modes — there is no separate client to install.
///
/// Each connection carries one request and one response, each a line of JSON.
enum Control {
    static let socketVariable = "JET_SOCKET"
    static let paneVariable = "JET_PANE"

    /// What a variable says, under its name now or the one it had as Whir,
    /// which scripts and notes to agents may still use.
    static func value(_ name: String, in environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        environment[name] ?? environment[legacy(name)]
    }

    static func legacy(_ name: String) -> String { "WHIR_" + name.dropFirst(4) }

    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("whir", isDirectory: true)
    }

    /// Panes are told which app they belong to, so a command run in one always
    /// reaches the window it is in, even with a second copy running.
    static var socketPath: String {
        value(socketVariable) ?? defaultPath
    }

    private static var defaultPath: String { directory.appendingPathComponent("control.sock").path }

    /// Where this app listens. One started from a pane of another, or beside it,
    /// must not take the other's socket away.
    static let serverPath: String = {
        let environment = ProcessInfo.processInfo.environment
        let path = value(paneVariable, in: environment) == nil ? value(socketVariable, in: environment) ?? defaultPath : defaultPath
        guard let other = connect(to: path) else { return path }
        close(other)
        return fallbackPath
    }()

    static var fallbackPath: String { directory.appendingPathComponent("control-\(getpid()).sock").path }

    static func address(for path: String) -> (sockaddr_un, socklen_t)? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        return (addr, socklen_t(MemoryLayout<sockaddr_un>.size))
    }

    static func connect(to path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, case (var addr, let length)? = address(for: path) else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // The other side may go at any moment, and that must not end us too.
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, length) }
        }
        guard result == 0 else { close(fd); return nil }
        return fd
    }

    static func write(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n > 0 { offset += n } else if n < 0, errno == EINTR { continue } else { return false }
            }
            return true
        }
    }

    /// Read one line, or nil if it never ends properly.
    static func readLine(from fd: Int32, limit: Int) -> Data? {
        var rest = Data()
        return readLine(from: fd, limit: limit, rest: &rest)
    }

    /// One of several: `rest` is what has arrived of the next.
    static func readLine(from fd: Int32, limit: Int, rest: inout Data) -> Data? {
        if let end = rest.firstIndex(of: 0x0a) {
            let line = Data(rest[..<end])
            rest = Data(rest[(end + 1)...])
            return line
        }
        var data = rest
        rest = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= limit {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return nil }
            if let end = buffer[0..<n].firstIndex(of: 0x0a) {
                data.append(contentsOf: buffer[0..<end])
                rest = Data(buffer[(end + 1)..<n])
                return data
            }
            data.append(contentsOf: buffer[0..<n])
        }
        return nil
    }
}

struct ControlRequest: Codable {
    var arguments: [String]
    /// Where the command was typed: relative paths mean something there.
    var directory: String
    /// The pane it was typed in, if it was one of ours.
    var pane: String?
    /// What was piped in, when the command asked for it with `-`.
    var input: String?
}

struct ControlResponse: Codable {
    var status: Int32 = 0
    /// For people: printed as is.
    var text = ""
    /// For programs: printed instead with `--json`.
    var json: String?
    var error: String?
    /// Printed apart from the answer, on stderr.
    var note: String?
    /// Another answer follows this one.
    var more: Bool?
}

/// One connected client, waiting for its answer.
final class ControlClient {
    private let fd: Int32
    private let queue = DispatchQueue(label: "dev.ptype.whir.control", qos: .userInitiated)
    private let lock = NSLock()
    private var waiting = 0

    init(fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    /// The command was interrupted, so nobody is waiting for the answer.
    var hasLeft: Bool {
        var byte: UInt8 = 0
        return recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT) == 0
    }

    func answer(_ response: ControlResponse) {
        guard var data = try? JSONEncoder().encode(response) else { return }
        data.append(0x0a)
        lock.withLock { waiting += 1 }
        queue.async {
            _ = Control.write(data, to: self.fd)
            self.lock.withLock { self.waiting -= 1 }
        }
    }

    /// It hasn't taken what it was sent yet.
    var isBehind: Bool { lock.withLock { waiting > 0 } }

    /// Someone reading along may stop to look for as long as they like.
    func allowPauses() {
        var never = timeval()
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &never, socklen_t(MemoryLayout<timeval>.size))
    }
}

final class ControlServer {
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    /// Called on the main queue.
    var onRequest: ((ControlRequest, ControlClient) -> Void)?

    func start() -> Bool {
        let path = Control.serverPath
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        unlink(path)

        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, case (var addr, let length)? = Control.address(for: path) else { return false }

        let bound = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
        }
        // Whoever can connect can type into your shells. Only you may, and the
        // door is locked before anyone is let through it by `listen`.
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 32) == 0 else {
            close(fd)
            fd = -1
            return false
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // Non-blocking so the accept loop can drain the backlog: two commands
        // arriving together must not leave one of them unaccepted.
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)

        let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        readSource.setEventHandler { [weak self] in
            self?.accept()
        }
        readSource.resume()
        source = readSource
        return true
    }

    /// Accept on the main queue, read on another: a client that connects and
    /// dawdles must never stall the UI.
    private func accept() {
        while true {
            let client = Darwin.accept(fd, nil, nil)
            guard client >= 0 else { return }
            handle(client: client)
        }
    }

    private func handle(client: Int32) {
        _ = fcntl(client, F_SETFD, FD_CLOEXEC)
        _ = fcntl(client, F_SETFL, 0)
        // A client that has gone must not take the app down with a signal.
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let connection = ControlClient(fd: client)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let line = Control.readLine(from: client, limit: 16 * 1024 * 1024) else { return }
            guard let request = try? JSONDecoder().decode(ControlRequest.self, from: line) else {
                connection.answer(ControlResponse(status: 1, error: "this jet and the one running are different versions"))
                return
            }
            DispatchQueue.main.async { self?.onRequest?(request, connection) }
        }
    }

    func stop() {
        source?.cancel()
        source = nil
        if fd >= 0 {
            close(fd)
            fd = -1
            // Deliberately leave the file behind: a quitting instance must not
            // unlink the socket a newly launched one has just bound.
        }
    }

    deinit {
        stop()
    }
}
