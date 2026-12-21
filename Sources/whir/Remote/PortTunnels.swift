import Foundation

/// A server on another computer, reached from here: `localhost:3000` printed in
/// a pane over there opens here through ssh, as though it ran on this Mac.
///
/// One tunnel for each computer and port, kept while Whir runs. The port here is
/// the same one where it is free, so the page's own links and sockets still work.
/// ssh hands a tunnel to the connection a computer's panes already share and
/// goes, so a tunnel is there as long as its port here answers.
@MainActor
enum PortTunnels {
    private struct Key: Hashable {
        var host: String
        var port: Int
    }

    private static var tunnels: [Key: (host: RemoteHost, port: Int)] = [:]

    /// An address that only means something on the computer it was printed on.
    static func isLocal(_ url: URL) -> Bool {
        guard ["http", "https", "ws", "wss"].contains(url.scheme?.lowercased() ?? ""), let host = url.host()?.lowercased() else { return false }
        return host == "localhost" || host.hasSuffix(".localhost") || host == "0.0.0.0" || host == "::1" || host == "[::1]"
            || host.wholeMatch(of: #/127(\.\d{1,3}){3}/#) != nil
    }

    /// The same address, reached from here.
    static func url(_ url: URL, on host: RemoteHost) async throws -> URL {
        guard isLocal(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let port = url.port ?? (["https", "wss"].contains(url.scheme?.lowercased()) ? 443 : 80)
        let local = try await tunnel(to: port, on: host)
        parts.host = "localhost"
        parts.port = local
        return parts.url ?? url
    }

    private static func tunnel(to port: Int, on host: RemoteHost) async throws -> Int {
        let key = Key(host: host.destination, port: port)
        if let open = tunnels[key], answers(open.port) { return open.port }

        let local = isFree(port) ? port : freePort()
        guard let local, let arguments = host.arguments(forwarding: port, to: local) else {
            throw CommandError("Whir couldn't find a free port here for \(host.name)'s port \(port)")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: RemoteHost.program)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let error = Pipe()
        process.standardError = error
        try process.run()

        // Ready once something answers here; gone if ssh gave up.
        for _ in 0..<150 {
            if answers(local) {
                tunnels[key] = (host, local)
                return local
            }
            if !process.isRunning, process.terminationStatus != 0 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        if process.isRunning { process.terminate() }
        let said = String(decoding: error.fileHandleForReading.availableData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        throw CommandError(said.isEmpty ? "\(host.name) didn't let Whir reach its port \(port)" : said)
    }

    /// Ended with Whir.
    static func closeAll() {
        for (key, tunnel) in tunnels {
            guard let arguments = tunnel.host.arguments(cancelling: key.port, to: tunnel.port) else { continue }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: RemoteHost.program)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
        }
        tunnels = [:]
    }

    // MARK: - Ports here

    /// On 127.0.0.1, or on ::1.
    private static func socket(_ port: Int, six: Bool = false, _ use: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Bool {
        let handle = Darwin.socket(six ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard handle >= 0 else { return false }
        defer { close(handle) }
        if six {
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = in_port_t(UInt16(port).bigEndian)
            address.sin6_addr = in6addr_loopback
            return withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { use(handle, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) == 0 }
            }
        }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { use(handle, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }

    /// Nothing here has it, on either address: `localhost` would find that
    /// first, and not the computer over there.
    private static func isFree(_ port: Int) -> Bool {
        (1024...65535).contains(port) && socket(port) { bind($0, $1, $2) } && !socket(port, six: true) { connect($0, $1, $2) }
    }

    private static func answers(_ port: Int) -> Bool { socket(port) { connect($0, $1, $2) } }

    /// One the system picks.
    private static func freePort() -> Int? {
        for _ in 0..<20 {
            let port = Int.random(in: 49152...65535)
            if isFree(port) { return port }
        }
        return nil
    }
}
