import AppKit
import Virtualization

/// A gbox this Jet is running. It goes on running with its pane closed, until it
/// is shut down or Jet quits.
@MainActor
final class GBox: NSObject, VZVirtualMachineDelegate {
    private(set) static var running: [String: GBox] = [:]
    /// Called once the last one has stopped.
    static var onAllStopped: (() -> Void)?

    let name: String
    let screen = GBoxScreen()
    private let machine: VZVirtualMachine
    private let lock: Int32

    static func named(_ name: String) throws -> GBox {
        if let box = running[name] { return box }
        let box = try GBox(name)
        running[name] = box
        box.machine.start { result in
            if case let .failure(error) = result {
                MainActor.assumeIsolated { box.end("\(name) didn't start: \(error.localizedDescription)") }
            }
        }
        return box
    }

    private init(_ name: String) throws {
        let folder = GBoxCommand.folder(name)
        guard GBoxCommand.running(name) == nil else { throw CommandError("\(name) is running somewhere else already") }
        let config = try JSONDecoder().decode(GBoxConfig.self, from: Data(contentsOf: folder.appendingPathComponent("config.json")))
        let made = try GBoxMachine.configuration(config, in: folder)
        let fd = open(folder.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CommandError("\(name) is running somewhere else already") }
        ftruncate(fd, 0)
        _ = "pane".withCString { write(fd, $0, strlen($0)) }
        lock = fd
        self.name = name
        machine = VZVirtualMachine(configuration: made)
        super.init()
        machine.delegate = self
        screen.virtualMachine = machine
        // Command stays Jet's, to move between panes.
        screen.capturesSystemKeys = false
        screen.automaticallyReconfiguresDisplay = true
        socket?.setSocketListener(installer, forPort: GBoxAgent.installPort)
    }

    private var socket: VZVirtioSocketDevice? { machine.socketDevices.first as? VZVirtioSocketDevice }
    private let installer = GBoxAgent.installer()

    /// Put one request to the agent inside, and wait for what it says.
    func ask(_ request: Data, timeout: TimeInterval) async throws -> Data {
        guard let socket else { throw CommandError("\(name) has no way in; stop it and start it again") }
        let connection: VZVirtioSocketConnection
        do {
            connection = try await withCheckedThrowingContinuation { done in
                socket.connect(toPort: GBoxAgent.port) { done.resume(with: $0) }
            }
        } catch {
            throw CommandError("Jet's agent isn't running in \(name)\nit starts once someone logs in there; if it never has, try: jet gbox setup \(name)")
        }
        defer { connection.close() }
        let fd = connection.fileDescriptor
        let answer: Data? = await Task.detached {
            var patience = timeval(tv_sec: Int(timeout), tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
            guard Control.write(request + [0x0a], to: fd) else { return nil }
            return Control.readLine(from: fd, limit: 16 << 20)
        }.value
        guard let answer else { throw CommandError("\(name)'s agent didn't answer", status: .timeout) }
        return answer
    }

    /// The power button, which the system inside may ask about or ignore.
    func shutDown() {
        if machine.canRequestStop { try? machine.requestStop() } else { turnOff() }
    }

    func turnOff() {
        guard machine.canStop else { return end(nil) }
        machine.stop { _ in MainActor.assumeIsolated { self.end(nil) } }
    }

    private func end(_ problem: String?) {
        guard Self.running[name] === self else { return }
        Self.running[name] = nil
        flock(lock, LOCK_UN)
        close(lock)
        if let problem { NSLog("%@", problem) }
        screen.pane?.onExit?()
        if Self.running.isEmpty { Self.onAllStopped?() }
    }

    nonisolated func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        MainActor.assumeIsolated { end(nil) }
    }

    nonisolated func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        MainActor.assumeIsolated { end("\(name) stopped: \(error.localizedDescription)") }
    }
}

/// The screen, which also takes the keyboard and pointer.
final class GBoxScreen: VZVirtualMachineView {
    weak var pane: GBoxPane?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { pane?.onFocus?() }
        return accepted
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }
}

/// A pane that shows a gbox's screen.
final class GBoxPane: NSView, PaneContent {
    let box: GBox
    var onFocus: (() -> Void)?
    var onExit: (() -> Void)?
    var onSearch: ((Int?, Int) -> Void)?
    var keyboardTarget: NSView { box.screen }
    var workingDirectory: String? { nil }
    var title: String { box.name }

    init(_ box: GBox) {
        self.box = box
        super.init(frame: .zero)
        let screen = box.screen
        screen.removeFromSuperview()
        screen.pane = self
        addSubview(screen)
    }

    override func layout() {
        super.layout()
        if box.screen.pane === self { box.screen.frame = bounds }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Closing the pane only stops looking.
    func shutDown() {
        guard box.screen.pane === self else { return }
        box.screen.pane = nil
        box.screen.removeFromSuperview()
    }

    func settle() {}
    func look(for text: String) {}
    func selectMatch(older: Bool) {}
    func endSearch() {}
}

extension GBoxCommand {
    /// The running ones, as the sidebar lists them: what each was given, and for
    /// how long it has been up.
    @MainActor static func shown() -> [BoxInfo] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter(Boxes.isName).sorted()
        return names.compactMap { name in
            switch running(name) {
            case nil: return nil
            // Another Jet's pane is not this one's to show.
            case .pane where GBox.running[name] == nil: return nil
            default: break
            }
            let config = (try? Data(contentsOf: folder(name).appendingPathComponent("config.json")))
                .flatMap { try? JSONDecoder().decode(GBoxConfig.self, from: $0) }
            let lock = try? FileManager.default.attributesOfItem(atPath: folder(name).appendingPathComponent("lock").path)
            let given = config.map { "\($0.cpus) CPUs, \($0.memory / 1024) GB" } ?? ""
            return BoxInfo(name: name, folder: config?.folder ?? given, memory: nil, since: lock?[.modificationDate] as? Date ?? Date())
        }
    }

    /// Press its power button.
    @MainActor static func shutDown(_ name: String) {
        if let box = GBox.running[name] { return box.shutDown() }
        if case .window(let pid) = running(name) { kill(pid, SIGTERM) }
    }
}

extension TabHost {
    /// Bring a gbox to the front: its pane, a new one beside this, or its window.
    @discardableResult
    func openScreen(_ name: String, beside target: (session: Session, panel: PanelView)) throws -> String {
        if let shown = GBox.running[name]?.screen.pane, let panel = shown.superview as? PanelView, let found = find(pane: panel.id) {
            reveal(found.panel, in: found.session)
            return panel.id
        }
        let pane = GBoxPane(try GBox.named(name))
        let room = target.session.room(beside: target.panel)
        guard let fresh = target.session.split(room.panel, axis: room.axis, content: pane, focus: false) else {
            throw CommandError("could not open a pane beside \(target.panel.id)")
        }
        return fresh.id
    }

    func showScreen(_ name: String) {
        if case .window(let pid) = GBoxCommand.running(name) {
            kill(pid, SIGUSR1)
            return
        }
        guard let session = current, let panel = session.focused else { return }
        do { try openScreen(name, beside: (session, panel)) } catch { NSSound.beep() }
    }
}
