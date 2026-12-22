import Containerization
import ContainerizationEXT4
import ContainerizationOCI
import Foundation
import SystemPackage

/// `whir-box prepare --root <dir> --kernel <file> [--image name]`
///     Make the image boxes start from, once: Alpine with ssh, git, tmux,
///     bash, node and the coding agents, as `<root>/<name>.ext4`.
/// `whir-box run --root <dir> --kernel <file> --name <name> --folder <dir> --box <dir>
///              [--image name] [--cpus n] [--memory mb] [--share mac:linux[:ro]]...`
///     Start a box and stay with it until it is stopped (SIGTERM). Its state
///     is written to `<box>/state.json` while it runs.
///
/// Jet runs this; it isn't meant to be typed.
enum Helper {
    static let initImage = "ghcr.io/apple/containerization/vminit:0.61.0"
    static let baseImage = "docker.io/library/alpine:3.22"
    /// What the base image gets on top of Alpine.
    static let packages = "openssh-server git tmux bash curl ca-certificates less ncurses nodejs npm ripgrep python3 make"
    /// The coding agents, from npm.
    static let agents = "@anthropic-ai/claude-code opencode-ai @openai/codex"
    /// The image as it is now. A change to what is in it changes this.
    static let currentImage = "base-2"

    static func main() async -> Int32 {
        var words = Array(CommandLine.arguments.dropFirst())
        guard !words.isEmpty else { return fail("say prepare or run") }
        let command = words.removeFirst()
        var options: [String: String] = [:]
        var shares: [String] = []
        while words.count >= 2, words[0].hasPrefix("--") {
            let key = String(words[0].dropFirst(2))
            if key == "share" { shares.append(words[1]) } else { options[key] = words[1] }
            words.removeFirst(2)
        }
        Self.shares = shares
        guard words.isEmpty else { return fail("didn't expect \(words.joined(separator: " "))") }
        do {
            switch command {
            case "prepare": try await prepare(options)
            case "run": try await run(options)
            case "desktop": try await Desktop.run(options)
            default: return fail("there is no command \(command)")
            }
            return 0
        } catch {
            return fail(String(describing: error))
        }
    }

    /// Folders shared in besides the box's own: `mac:linux` or `mac:linux:ro`.
    static var shares: [String] = []

    static func fail(_ text: String) -> Int32 {
        FileHandle.standardError.write(Data("whir-box: \(text)\n".utf8))
        return 1
    }

    static func say(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    static func need(_ options: [String: String], _ key: String) throws -> String {
        guard let value = options[key], !value.isEmpty else { throw Problem("--\(key) is needed") }
        return value
    }

    static func manager(_ options: [String: String]) async throws -> ContainerManager {
        let root = URL(fileURLWithPath: try need(options, "root"))
        let kernel = Kernel(path: URL(fileURLWithPath: try need(options, "kernel")), platform: .linuxArm)
        let store = try ImageStore(path: root.appendingPathComponent("store"))
        return try await ContainerManager(kernel: kernel, initfsReference: initImage, imageStore: store, network: try await network())
    }

    /// macOS can refuse a network for a moment, while one a box just let go
    /// of is still being taken down, so it is asked again before giving up.
    static func network() async throws -> VmnetNetwork {
        var tries = 0
        while true {
            do { return try VmnetNetwork() } catch {
                tries += 1
                guard tries < 8 else { throw error }
                try await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    // MARK: - The image

    static func prepare(_ options: [String: String]) async throws {
        let root = URL(fileURLWithPath: try need(options, "root"))
        let base = root.appendingPathComponent((options["image"] ?? currentImage) + ".ext4")
        guard !FileManager.default.fileExists(atPath: base.path) else { return say("ready") }
        say("getting Linux")
        var manager = try await manager(options)
        let image = try await manager.imageStore.get(reference: baseImage, pull: true)
        let id = "whir-prepare-\(getpid())"
        try? manager.delete(id)
        let output = Lines()
        // Root's shell is bash, so Jet can bring its marks; git is told the
        // shared folders are safe, as they belong to someone else in here.
        let script = """
            set -e
            apk add --no-cache \(packages)
            npm install -g --no-fund --no-audit \(agents)
            sed -i 's#^root:x:0:0:root:/root:/bin/sh$#root:x:0:0:root:/root:/bin/bash#' /etc/passwd
            git config --system safe.directory '*'
            rm -f /etc/motd
            """
        say("installing \(packages), and \(agents)")
        let container = try await manager.create(
            id, image: image, rootfsSizeInBytes: 4096.mib(), networking: true,
            vm: VMResources(cpus: 4, memoryInBytes: 2048.mib() + VMResources.guestMemoryOverhead)
        ) { config in
            config.cpus = 4
            config.memoryInBytes = 2048.mib()
            config.process.arguments = ["/bin/sh", "-c", script]
            config.process.stdout = output
            config.process.stderr = output
        }
        defer { try? manager.delete(id) }
        try await container.create()
        try await container.start()
        let status = try await container.wait()
        try await container.stop()
        guard status.exitCode == 0 else { throw Problem("installing failed (\(status.exitCode)):\n\(output.text.suffix(2000))") }
        let made = manager.imageStore.path.appendingPathComponent("containers/\(id)/rootfs.ext4")
        try FileManager.default.moveItem(at: made, to: base)
        say("ready")
    }

    // MARK: - A box

    static func run(_ options: [String: String]) async throws {
        let root = URL(fileURLWithPath: try need(options, "root"))
        let name = try need(options, "name")
        let folder = try need(options, "folder")
        let box = URL(fileURLWithPath: try need(options, "box"))
        let cpus = Int(options["cpus"] ?? "") ?? 4
        let memory = UInt64(options["memory"] ?? "") ?? 2048
        let base = root.appendingPathComponent((options["image"] ?? currentImage) + ".ext4").path
        guard FileManager.default.fileExists(atPath: base) else { throw Problem("there is no image yet; prepare one first") }

        // Its own disk, kept between starts: whatever is installed stays.
        let disk = box.appendingPathComponent("disk.ext4").path
        if !FileManager.default.fileExists(atPath: disk) {
            let formatter = try EXT4.Formatter(FilePath(disk), minDiskSize: 32 * 1024.mib())
            try formatter.close()
        }

        var manager = try await manager(options)
        let image = try await manager.imageStore.get(reference: baseImage)
        let id = "whir-box-\(name)"
        // Left over from a box that didn't stop cleanly.
        try? manager.delete(id)
        let log = Lines(echo: true)
        let boot = """
            set -e
            mkdir -p /root/.ssh /etc/ssh
            chmod 700 /root/.ssh
            cp /.whir/authorized_keys /root/.ssh/authorized_keys
            chmod 600 /root/.ssh/authorized_keys
            cp /.whir/host_key /etc/ssh/ssh_host_ed25519_key
            chmod 600 /etc/ssh/ssh_host_ed25519_key
            exec /usr/sbin/sshd -D -e -h /etc/ssh/ssh_host_ed25519_key \\
                -o PermitRootLogin=prohibit-password -o PasswordAuthentication=no \\
                -o KbdInteractiveAuthentication=no -o UseDNS=no \\
                -o AllowTcpForwarding=yes -o AllowStreamLocalForwarding=yes -o PrintMotd=no \\
                -o 'SetEnv=CLAUDE_CONFIG_DIR=/root/.claude USE_BUILTIN_RIPGREP=0'
            
            """
        let container = try await manager.create(
            id, image: image,
            rootfs: .block(format: "ext4", source: base, destination: "/", options: ["ro"]),
            writableLayer: .block(format: "ext4", source: disk, destination: "/", options: []),
            networking: true,
            vm: VMResources(cpus: cpus, memoryInBytes: memory.mib() + VMResources.guestMemoryOverhead)
        ) { config in
            config.cpus = cpus
            config.memoryInBytes = memory.mib()
            config.hostname = name
            config.process.arguments = ["/bin/sh", "-c", boot]
            config.process.workingDirectory = "/"
            config.process.stdout = log
            config.process.stderr = log
            // The folder, at the same path as on the Mac, and the keys.
            config.mounts.append(.share(source: folder, destination: folder))
            config.mounts.append(.share(source: box.appendingPathComponent("run").path, destination: "/.whir", options: ["ro"]))
            // The agents' sign-ins, and anything else Jet was told to share.
            for share in shares {
                let parts = share.split(separator: ":").map(String.init)
                guard parts.count >= 2 else { continue }
                config.mounts.append(.share(source: parts[0], destination: parts[1], options: parts.count > 2 && parts[2] == "ro" ? ["ro"] : []))
            }
            var hosts = Hosts.default
            if let interface = config.interfaces.first {
                hosts.entries.append(Hosts.Entry(ipAddress: interface.ipv4Address.address.description, hostnames: [name]))
            }
            config.hosts = hosts
        }
        let stateFile = box.appendingPathComponent("state.json")
        defer {
            try? FileManager.default.removeItem(at: stateFile)
            try? manager.delete(id)
        }

        let started = Date()
        try await container.create()
        try await container.start()
        let address = container.interfaces.first?.ipv4Address.address.description

        // Stopping it is a signal to this process.
        let stopping = Stopping(container)
        for signal in [SIGTERM, SIGINT, SIGHUP] {
            Foundation.signal(signal, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signal, queue: .main)
            source.setEventHandler { stopping.stop() }
            source.resume()
            stopping.sources.append(source)
        }

        func write(ready: Bool, memory used: UInt64?) {
            var state: [String: Any] = [
                "name": name, "folder": folder, "pid": Int(getpid()), "started": started.timeIntervalSince1970,
                "ready": ready, "cpus": cpus, "memory": memory,
            ]
            if let address { state["address"] = address }
            if let used { state["used"] = used }
            if let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) {
                try? data.write(to: stateFile, options: .atomic)
            }
        }
        write(ready: false, memory: nil)

        // What it is using, now and then, for the sidebar.
        let watcher = Task {
            var ready = false
            while !Task.isCancelled {
                if !ready, let address { ready = answers(address, port: 22) }
                let used = try? await container.statistics(categories: .memory).memory?.usageBytes
                write(ready: ready, memory: used)
                try? await Task.sleep(nanoseconds: ready ? 5_000_000_000 : 100_000_000)
            }
        }
        let status = try await container.wait()
        watcher.cancel()
        try? await container.stop()
        if !stopping.asked { say("the box stopped by itself (\(status.exitCode))") }
    }

    /// Whether something listens at that address.
    static func answers(_ address: String, port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var target = sockaddr_in()
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        guard inet_pton(AF_INET, address, &target.sin_addr) == 1 else { return false }
        var patience = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        return withUnsafePointer(to: &target) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }
}

final class Stopping: @unchecked Sendable {
    let container: LinuxContainer
    var sources: [DispatchSourceSignal] = []
    private(set) var asked = false
    init(_ container: LinuxContainer) { self.container = container }

    func stop() {
        guard !asked else { return }
        asked = true
        Task { try? await self.container.stop() }
    }
}

/// Output from inside, kept for when something goes wrong.
final class Lines: Writer, @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let echo: Bool
    init(echo: Bool = false) { self.echo = echo }

    func write(_ data: Data) throws {
        lock.lock()
        self.data.append(data)
        if self.data.count > 1 << 20 { self.data.removeFirst(self.data.count - (1 << 19)) }
        lock.unlock()
        if echo { FileHandle.standardOutput.write(data) }
    }

    func close() throws {}

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

struct Problem: Error, CustomStringConvertible {
    var description: String
    init(_ text: String) { description = text }
}

exit(await Helper.main())
