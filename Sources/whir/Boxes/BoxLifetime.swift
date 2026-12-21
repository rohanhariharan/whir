import Foundation

/// Boxes that nothing uses stop after a while, as Settings says. In use means
/// an ssh into it is open: a pane on it, `whir box ssh`, or a tunnel.
@MainActor
final class BoxLifetime {
    static let shared = BoxLifetime()

    /// When each box was last seen in use.
    private var lastUsed: [String: Date] = [:]
    private var timer: Timer?
    private var isLooking = false

    func start() {
        guard timer == nil, Boxes.unavailable == nil else { return }
        let timer = Timer(timeInterval: 30, repeats: true) { _ in MainActor.assumeIsolated { BoxLifetime.shared.look() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func look() {
        let minutes = Preferences.boxIdleMinutes
        guard minutes > 0 else { return lastUsed = [:] }
        guard !isLooking else { return }
        isLooking = true
        DispatchQueue.global(qos: .utility).async {
            let boxes = Boxes.running().filter(\.ready)
            let used = Set(boxes.map(\.name).filter(Self.isInUse))
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.decide(boxes, used: used, minutes: minutes) }
            }
        }
    }

    private func decide(_ boxes: [Boxes.Box], used: Set<String>, minutes: Int) {
        isLooking = false
        let now = Date()
        lastUsed = lastUsed.filter { name, _ in boxes.contains { $0.name == name } }
        for box in boxes {
            if used.contains(box.name) { lastUsed[box.name] = now; continue }
            // A box nobody has used yet counts from when it started.
            let since = lastUsed[box.name] ?? max(box.started, now.addingTimeInterval(-30))
            lastUsed[box.name] = since
            guard now.timeIntervalSince(since) >= Double(minutes * 60) else { continue }
            lastUsed[box.name] = nil
            DispatchQueue.global(qos: .utility).async { Boxes.stop(box.name) }
        }
    }

    /// Whether any ssh on this Mac is talking to the box.
    nonisolated private static func isInUse(_ name: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-f", "--", Boxes.prefix + name + "( |$)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return true }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// Quitting: stop every box, if Settings says to. They are told and left to
    /// stop by themselves, so quitting doesn't wait.
    nonisolated static func quitting() {
        guard Preferences.stopsBoxesOnQuit else { return }
        for box in Boxes.running() { kill(box.pid, SIGTERM) }
    }
}
