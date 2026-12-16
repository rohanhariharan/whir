import Darwin
import Foundation

/// A unix socket in Application Support: the app listens, `whir <command>`
/// speaks. One binary, two modes — there is no separate client to install.
enum Control {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("whir", isDirectory: true)
    }

    static var socketPath: String {
        directory.appendingPathComponent("control.sock").path
    }

    static func address(for path: String) -> (sockaddr_un, socklen_t) {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let limit = MemoryLayout.size(ofValue: addr.sun_path) - 1
        let bytes = Array(path.utf8.prefix(limit))
        withUnsafeMutablePointer(to: &addr.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: limit) { chars in
                for (index, byte) in bytes.enumerated() {
                    chars[index] = CChar(bitPattern: byte)
                }
            }
        }
        return (addr, socklen_t(MemoryLayout<sockaddr_un>.size))
    }

    static func send(_ command: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var (addr, length) = address(for: socketPath)
        let connected = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                connect(fd, sockaddrPointer, length)
            }
        }
        guard connected == 0 else { return false }

        let bytes = Array((command + "\n").utf8)
        let written = bytes.withUnsafeBufferPointer { buffer in
            write(fd, buffer.baseAddress, buffer.count)
        }
        return written == bytes.count
    }
}

final class ControlServer {
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    var onCommand: ((String) -> Void)?

    func start() -> Bool {
        try? FileManager.default.createDirectory(at: Control.directory, withIntermediateDirectories: true)
        unlink(Control.socketPath)

        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }

        var (addr, length) = Control.address(for: Control.socketPath)
        let bound = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(fd, sockaddrPointer, length)
            }
        }
        guard bound == 0, listen(fd, 32) == 0 else {
            close(fd)
            fd = -1
            return false
        }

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
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var timeout = timeval(tv_sec: 0, tv_usec: 200_000)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

            var buffer = [UInt8](repeating: 0, count: 1024)
            let count = Darwin.read(client, &buffer, buffer.count)
            close(client)
            guard count > 0 else { return }

            let command = String(decoding: buffer[0..<count], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else { return }
            DispatchQueue.main.async { self?.onCommand?(command) }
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
