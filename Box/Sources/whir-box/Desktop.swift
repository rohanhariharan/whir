import AppKit
import Virtualization

/// `whir-box desktop --name <name> --dir <folder>`
///     A whole computer with a screen: EFI, a disk, and at first an installer's
///     ISO, in a window of its own. `<folder>/config.json` says how it is made.
///     SIGTERM asks it to shut down, SIGINT turns it off, SIGUSR1 shows it.
@MainActor
final class Desktop: NSObject, NSApplicationDelegate, NSWindowDelegate, VZVirtualMachineDelegate {
    private static var running: Desktop?

    private let name: String
    private let machine: VZVirtualMachine
    private var window: NSWindow?
    private var sources: [DispatchSourceSignal] = []
    private var lock: Int32 = -1

    static func run(_ options: [String: String]) async throws {
        let name = try Helper.need(options, "name")
        let folder = URL(fileURLWithPath: try Helper.need(options, "dir"))
        // Held for as long as this runs, which is how Jet knows that it does.
        let lock = open(folder.appendingPathComponent("lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Problem("\(name) is running already") }
        ftruncate(lock, 0)
        _ = "\(getpid())".withCString { write(lock, $0, strlen($0)) }

        let desktop = try Desktop(name: name, folder: folder)
        desktop.lock = lock
        running = desktop
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = desktop
        // The app's loop must not run inside this task: it would hold the main
        // queue for good, and the machine's start waits its turn on that queue.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated { app.run() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        // It leaves by exit.
        while true { try await Task.sleep(nanoseconds: 3_600_000_000_000) }
    }

    private init(name: String, folder: URL) throws {
        self.name = name
        let config = try JSONDecoder().decode(GBoxConfig.self, from: Data(contentsOf: folder.appendingPathComponent("config.json")))
        machine = VZVirtualMachine(configuration: try GBoxMachine.configuration(config, in: folder))
        super.init()
        machine.delegate = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let view = VZVirtualMachineView()
        view.virtualMachine = machine
        view.capturesSystemKeys = true
        view.automaticallyReconfiguresDisplay = true
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        window.title = name
        window.contentView = view
        window.delegate = self
        window.collectionBehavior = .fullScreenPrimary
        window.center()
        self.window = window
        show()
        window.makeFirstResponder(view)

        for (number, act) in [(SIGTERM, { [weak self] in self?.shutDown() }), (SIGINT, { [weak self] in self?.turnOff() }), (SIGUSR1, { [weak self] in self?.show() })] {
            Foundation.signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { act() } }
            source.resume()
            sources.append(source)
        }
        machine.start { result in
            if case let .failure(error) = result { MainActor.assumeIsolated { Self.end("it didn't start: \(error.localizedDescription)", 1) } }
        }
    }

    private func show() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The power button, which the system inside may ask about or ignore.
    private func shutDown() {
        if machine.canRequestStop { try? machine.requestStop() } else { turnOff() }
    }

    private func turnOff() {
        guard machine.canStop else { Self.end("turned off", 0) }
        machine.stop { _ in MainActor.assumeIsolated { Self.end("turned off", 0) } }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Shut down \(name)?"
        alert.informativeText = "Turning it off is like pulling the plug: anything not saved inside is lost."
        alert.addButton(withTitle: "Shut Down")
        alert.addButton(withTitle: "Turn Off")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: sender) { [weak self] answer in
            if answer == .alertFirstButtonReturn { self?.shutDown() }
            if answer == .alertSecondButtonReturn { self?.turnOff() }
        }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        shutDown()
        return .terminateCancel
    }

    nonisolated func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        MainActor.assumeIsolated { Self.end("shut down", 0) }
    }

    nonisolated func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        MainActor.assumeIsolated { Self.end("it stopped: \(error.localizedDescription)", 1) }
    }

    private static func end(_ words: String, _ status: Int32) -> Never {
        Helper.say(words)
        exit(status)
    }
}
