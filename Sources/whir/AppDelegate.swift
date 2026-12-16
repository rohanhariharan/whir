import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var tabs: TabHost!
    private let control = ControlServer()
    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()

        let theme = Theme.current
        let frame = NSRect(x: 0, y: 0, width: 1240, height: 780)

        window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "whir"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = theme.chrome
        // An empty toolbar makes the title bar tall enough to hold a row of
        // controls and centres the traffic lights on it.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 640, height: 400)

        tabs = TabHost(frame: frame)
        tabs.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView(frame: frame)
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.chrome.cgColor
        content.addSubview(tabs)

        NSLayoutConstraint.activate([
            tabs.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tabs.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tabs.topAnchor.constraint(equalTo: content.topAnchor),
            tabs.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])

        window.contentView = content
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        NotificationCenter.default.addObserver(
            self, selector: #selector(mainWindowWillClose),
            name: NSWindow.willCloseNotification, object: window
        )

        startControl()

        if let shot = ProcessInfo.processInfo.environment["WHIR_SHOT"] {
            scheduleScreenshot(to: shot)
        }
    }

    /// Settings is an accessory: the app ends with its main window.
    @objc private func mainWindowWillClose(_ notification: Notification) {
        SettingsWindow.shared.close()
    }

    func applicationWillTerminate(_ notification: Notification) {
        control.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    // MARK: - Chrome

    // MARK: - Control

    private func startControl() {
        control.onCommand = { [weak self] command in
            self?.handle(command)
        }
        _ = control.start()
    }

    private func handle(_ command: String) {
        let lower = command.lowercased()

        switch lower {
        case "split right", "split", "panel", "split horizontal":
            tabs.current?.split(axis: .horizontal)
        case "split down", "split vertical":
            tabs.current?.split(axis: .vertical)
        case "close", "close panel":
            tabs.current?.close()
        case "focus left":
            tabs.current?.focus(direction: .left)
        case "focus right":
            tabs.current?.focus(direction: .right)
        case "focus up":
            tabs.current?.focus(direction: .up)
        case "focus down":
            tabs.current?.focus(direction: .down)
        case "tab new", "tab":
            tabs.addSession()
        case "tab close":
            tabs.closeCurrentSession()
        case "tab next":
            tabs.selectNext()
        case "sidebar", "toggle sidebar":
            tabs.toggleSidebar()
        case "workspace new":
            tabs.addWorkspace()
        case "settings":
            SettingsWindow.shared.show()
        default:
            if lower == "where" {
                let frame = window.frame
                let screen = window.screen?.frame.height ?? 0
                let line = "\(frame.minX) \(frame.minY) \(frame.width) \(frame.height) \(screen)"
                try? line.write(toFile: "/tmp/whir.frame", atomically: true, encoding: .utf8)
                return
            }
            if lower == "vt" {
                let text = tabs.current?.focused?.terminal.diagnostics ?? "no panel\n"
                try? text.write(toFile: "/tmp/whir.vt", atomically: true, encoding: .utf8)
                return
            }
            if lower == "frames" {
                var out = "content=\(window.contentView!.bounds)\n"
                if let host = tabs {
                    out += "host=\(host.bounds)\n"
                    out += host.dumpFrames
                }
                try? out.write(toFile: "/tmp/whir.frames", atomically: true, encoding: .utf8)
                return
            }
            if lower == "mouse" {
                guard let terminal = tabs.current?.focused?.terminal else { return }
                var bytes = terminal.debugMousePress()
                let modeResult = bytes.isEmpty ? terminal.debugForceTracking() : -2
                if bytes.isEmpty { bytes = terminal.debugMousePress() }
                let hex = bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
                try? "mouse=\(hex)\ncount=\(bytes.count)\nforced=\(modeResult)\n"
                    .write(toFile: "/tmp/whir.mouse", atomically: true, encoding: .utf8)
                return
            }
            if lower.hasPrefix("metalshot ") {
                let path = String(command.dropFirst(10)).trimmingCharacters(in: .whitespaces)
                tabs.current?.focused?.terminal.snapshotImage(to: path)
                return
            }
            if lower.hasPrefix("shot ") {
                let path = String(command.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                capture(to: path)
            }
        }
    }

    // MARK: - Actions

    @objc private func splitRight(_ sender: Any?) { tabs.current?.split(axis: .horizontal) }
    @objc private func splitDown(_ sender: Any?) {
        tabs.current?.split(axis: .vertical)
    }
    @objc private func closePanel(_ sender: Any?) {
        // ⌘W closes whatever is in front, and that may be Settings.
        if let front = NSApp.keyWindow, front !== window { front.performClose(sender) }
        else { tabs.current?.close() }
    }
    @objc private func find(_ sender: Any?) { tabs.current?.focused?.showFind() }
    @objc private func findOlder(_ sender: Any?) { tabs.current?.focused?.findNext(older: true) }
    @objc private func findNewer(_ sender: Any?) { tabs.current?.focused?.findNext(older: false) }
    @objc private func showSettings(_ sender: Any?) { SettingsWindow.shared.show() }
    @objc private func focusLeft(_ sender: Any?) { tabs.current?.focus(direction: .left) }
    @objc private func focusRight(_ sender: Any?) { tabs.current?.focus(direction: .right) }
    @objc private func focusUp(_ sender: Any?) {
        tabs.current?.focus(direction: .up)
    }
    @objc private func focusDown(_ sender: Any?) { tabs.current?.focus(direction: .down) }
    @objc private func newTab(_ sender: Any?) { tabs.addSession() }
    @objc private func closeTab(_ sender: Any?) { tabs.closeCurrentSession() }
    @objc private func nextTab(_ sender: Any?) { tabs.selectNext() }
    @objc private func newWorkspace(_ sender: Any?) { tabs.addWorkspace() }
    @objc private func toggleSidebar(_ sender: Any?) { tabs.toggleSidebar() }

    // MARK: - Screenshot hook

    private func capture(to path: String) {
        // AppKit can't see Metal content, so each visible terminal is rendered
        // offscreen and drawn into the capture where it sits.
        guard let content = window.contentView else { return }
        let view = content.superview ?? content
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            for panel in tabs.current?.allPanels() ?? [] {
                guard let image = panel.terminal.snapshotImage() else { continue }
                let frame = panel.terminal.convert(panel.terminal.bounds, to: nil)
                let scale = window.backingScaleFactor
                let size = NSSize(width: image.size.width / scale, height: image.size.height / scale)
                // Inset past the rounded corners and the focus edge.
                NSBezierPath(rect: frame.insetBy(dx: 4, dy: 4)).addClip()
                image.draw(in: NSRect(
                    x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height
                ))
                NSGraphicsContext.current?.cgContext.resetClip()
                // Whatever sits over the terminal was just painted out.
                for overlay in panel.subviews where overlay !== panel.terminal {
                    guard let rep = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) else { continue }
                    overlay.cacheDisplay(in: overlay.bounds, to: rep)
                    rep.draw(
                        in: overlay.convert(overlay.bounds, to: nil), from: .zero,
                        operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil
                    )
                }
            }
            NSGraphicsContext.restoreGraphicsState()
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: path))
            }
        }
    }

    private func scheduleScreenshot(to path: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.capture(to: path)
            NSApp.terminate(nil)
        }
    }

    // MARK: - Menu

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About whir", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        add(appMenu, "Settings…", #selector(showSettings(_:)), ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit whir", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        add(fileMenu, "New Session", #selector(newTab(_:)), "t")
        add(fileMenu, "New Workspace", #selector(newWorkspace(_:)), "n", [.command, .shift])
        add(fileMenu, "Close Session", #selector(closeTab(_:)), "W", [.command, .shift])
        add(fileMenu, "Toggle Sidebar", #selector(toggleSidebar(_:)), "\\", [.command])
        fileMenu.addItem(.separator())
        add(fileMenu, "Next Tab", #selector(nextTab(_:)), "]", [.command, .shift])
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let paneItem = NSMenuItem()
        let paneMenu = NSMenu(title: "Pane")
        add(paneMenu, "Split Right", #selector(splitRight(_:)), "d")
        add(paneMenu, "Split Down", #selector(splitDown(_:)), "D")
        paneMenu.addItem(.separator())
        add(paneMenu, "Close Panel", #selector(closePanel(_:)), "w")
        paneMenu.addItem(.separator())
        add(paneMenu, "Focus Left", #selector(focusLeft(_:)), String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.command, .option])
        add(paneMenu, "Focus Right", #selector(focusRight(_:)), String(UnicodeScalar(NSRightArrowFunctionKey)!), [.command, .option])
        add(paneMenu, "Focus Up", #selector(focusUp(_:)), String(UnicodeScalar(NSUpArrowFunctionKey)!), [.command, .option])
        add(paneMenu, "Focus Down", #selector(focusDown(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!), [.command, .option])
        paneItem.submenu = paneMenu
        main.addItem(paneItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        // No target: these go to whatever is being edited, terminal or text box.
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        add(editMenu, "Find…", #selector(find(_:)), "f")
        add(editMenu, "Find Older", #selector(findOlder(_:)), "g")
        add(editMenu, "Find Newer", #selector(findNewer(_:)), "g", [.command, .shift])
        editItem.submenu = editMenu
        main.addItem(editItem)

        NSApp.mainMenu = main
    }

    private func add(
        _ menu: NSMenu,
        _ title: String,
        _ action: Selector,
        _ key: String,
        _ modifiers: NSEvent.ModifierFlags = [.command]
    ) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        menu.addItem(item)
    }
}
