import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var tabs: TabHost!
    private let control = ControlServer()
    private var commands: CommandRunner?

    /// An update from Whir lands where Whir was, so the file is still called
    /// that. Give it its own name and open it again from there.
    private func takeOwnName() -> Bool {
        let old = Bundle.main.bundleURL
        let new = old.deletingLastPathComponent().appendingPathComponent("Jet.app")
        guard old.lastPathComponent == "Whir.app", ProcessInfo.processInfo.environment["WHIR_BACKGROUND"] == nil,
              !old.path.contains("/AppTranslocation/"), !FileManager.default.fileExists(atPath: new.path),
              (try? FileManager.default.moveItem(at: old, to: new)) != nil else { return false }
        let again = Process()
        again.executableURL = URL(fileURLWithPath: "/bin/sh")
        again.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$2\"", "sh", String(getpid()), new.path]
        guard (try? again.run()) != nil else {
            try? FileManager.default.moveItem(at: new, to: old)
            return false
        }
        exit(0)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if takeOwnName() { return }
        buildMenu()
        Notifier.shared.onOpen = { [weak self] pane in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.window.makeKeyAndOrderFront(nil)
            self.tabs.revealAgent(pane)
        }
        Notifier.shared.start()

        let theme = Theme.current
        var frame = NSRect(x: 0, y: 0, width: 1240, height: 780)
        let (running, cut) = Keeping.isOn ? Keeping.lookAround() : ([], [])
        let before = running.isEmpty && cut.isEmpty ? nil : (Layout.load() ?? Layout(workspaces: [], active: 0)).keeping(running, cut: cut)

        window = MainWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Jet"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // See-through for the glass. Doing this once the content is going in
        // leaves the title bar, and its buttons, underneath it.
        window.isOpaque = false
        window.backgroundColor = .clear
        // An empty toolbar makes the title bar tall enough to hold a row of
        // controls and centres the traffic lights on it.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 640, height: 400)

        window.center()
        // Back where it was, so every terminal has the size it had.
        if let was = before?.window, was.count == 4, was.allSatisfy(\.isFinite) {
            let was = NSRect(x: was[0], y: was[1], width: was[2], height: was[3])
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersection(was).width > 100 && $0.visibleFrame.intersection(was).height > 100 }) {
                window.setFrame(was, display: false)
                frame = window.contentLayoutRect.isEmpty ? frame : NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
            }
        }
        window.delegate = self

        // Asked even when there is something to go back to, so it is settled.
        let isNew = Preferences.needsWelcome() && before == nil
        let isTest = ProcessInfo.processInfo.environment["WHIR_BACKGROUND"] != nil
        CommandLink.installShellStartup()
        tabs = TabHost(
            frame: frame, before: before,
            welcome: isTest ? ProcessInfo.processInfo.environment["WHIR_WELCOME"] != nil : isNew
        )
        tabs.translatesAutoresizingMaskIntoConstraints = false

        let content = GlassView(frame: frame)
        content.addSubview(tabs)

        NSLayoutConstraint.activate([
            tabs.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tabs.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tabs.topAnchor.constraint(equalTo: content.topAnchor),
            tabs.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])

        window.contentView = content
        if ProcessInfo.processInfo.environment["WHIR_BACKGROUND"] == nil {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            // For tests: behind everything, so they can run while you work.
            window.orderBack(nil)
        }

        NotificationCenter.default.addObserver(
            self, selector: #selector(mainWindowWillClose),
            name: NSWindow.willCloseNotification, object: window
        )

        startControl()
        DropDown.shared.tabs = tabs
        DropDown.shared.listen()
        toOpen.forEach { Opening.open($0, in: tabs) }
        toOpen = []
        tabs.removeOldLogs()
        Updates.shared.start()
        BoxLifetime.shared.start()
        Updates.shared.showChanges(in: window)
        Updater.shared.restart = { [weak self] app in self?.restart(app) }
        Updater.shared.mayRestart = { [weak self] in self?.mayRestart() ?? true }

        if let shot = ProcessInfo.processInfo.environment["WHIR_SHOT"] {
            scheduleScreenshot(to: shot)
        }
    }

    /// Asked to open before there was anywhere to.
    private var toOpen: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        guard tabs != nil else { return toOpen += urls }
        urls.forEach { Opening.open($0, in: tabs) }
    }

    /// Settings is an accessory: the app ends with its main window.
    @objc private func mainWindowWillClose(_ notification: Notification) {
        SettingsWindow.shared.close()
    }

    func applicationWillTerminate(_ notification: Notification) {
        control.stop()
        PortTunnels.closeAll()
        BoxLifetime.quitting()
        TerminalSession.waitForEndings()
    }

    // MARK: - Quitting

    /// Set once it is settled whether terminals stay, so nobody is asked twice.
    private var keepsTerminals: Bool?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let keep = keepsTerminals ?? whetherToKeep() else { return .terminateCancel }
        keepsTerminals = keep
        if keep { tabs.endIdleDrop() }
        if keep, !tabs.terminals.isEmpty {
            tabs.saveLayout()
        } else {
            tabs.endEverything()
            if Keeping.isOn { Layout.forget() }
        }
        return shutDownBoxes()
    }

    /// A gbox in a pane can't outlive Jet, so each is asked to shut down, and
    /// given a while to.
    private func shutDownBoxes() -> NSApplication.TerminateReply {
        guard !GBox.running.isEmpty else { return .terminateNow }
        var answered = false
        let leave = {
            guard !answered else { return }
            answered = true
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        GBox.onAllStopped = leave
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { MainActor.assumeIsolated { leave() } }
        GBox.running.values.forEach { $0.shutDown() }
        return .terminateLater
    }

    /// With keeping off, restarting ends whatever is running.
    private func mayRestart() -> Bool {
        let programs = tabs.runningPrograms
        guard !Keeping.isOn, !programs.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "Update and stop what’s running?"
        alert.informativeText = "Jet restarts to update, which stops \(programs.formatted())."
        alert.addButton(withTitle: "Update and Stop")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Into the new version, around the same terminals.
    private func restart(_ app: URL) {
        keepsTerminals = Keeping.isOn
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while kill -0 $0 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$1\"", "\(getpid())", app.path]
        try? waiter.run()
        NSApp.terminate(nil)
    }

    /// Nil to stay open after all.
    private func whetherToKeep() -> Bool? {
        guard Keeping.isOn, !tabs.terminals.isEmpty else { return false }
        // The Mac is shutting down or logging out, which ends them anyway. If it
        // is called off they are still here.
        let reason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        if let reason = reason?.typeCodeValue ?? reason?.enumCodeValue, reason != 0 { return true }
        switch Preferences.quitting {
        case .keep: return true
        case .stop: return false
        case .ask: break
        }
        let programs = tabs.runningPrograms
        guard !programs.isEmpty else { return false }

        let alert = NSAlert()
        alert.messageText = "Keep your terminals running?"
        let shown = programs.count > 4 ? programs.prefix(3) + ["\(programs.count - 3) more"] : programs[...]
        alert.informativeText = "\(ListFormatter.localizedString(byJoining: Array(shown))) \(programs.count == 1 ? "is" : "are") still running. "
            + "Keep them, and they carry on without Jet and are here when you open it again."
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Stop and Quit")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Always do this"
        let answer = alert.runModal()
        guard answer != .alertThirdButtonReturn else { return nil }
        let keep = answer == .alertFirstButtonReturn
        if alert.suppressionButton?.state == .on { Preferences.quitting = keep ? .keep : .stop }
        return keep
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    // MARK: - Control

    private func startControl() {
        let runner = CommandRunner(tabs: tabs)
        runner.develop = { [weak self] words, request in try await self?.develop(words, request) }
        control.onRequest = { runner.answer($0, $1) }
        commands = runner
        if control.start() { CommandLink.install() }
    }

    /// Dev hooks, for checking what is on screen without looking at it.
    @MainActor
    private func develop(_ words: [String], _ request: ControlRequest) async throws -> String? {
        switch words.first {
        case "shot":
            if words.count == 3, words[1] == "settings" {
                return try SettingsWindow.shared.capture(to: words[2])
            }
            guard words.count == 2 else { throw CommandError("say where to save it", status: .usage) }
            let path = URL(fileURLWithPath: words[1], relativeTo: URL(fileURLWithPath: request.directory, isDirectory: true)).path
            await capture(to: path)
            return path
        case "develop-tab":
            guard words.count == 3, let tab = ProjectView.Tab(rawValue: words[2]), let project = tabs.find(pane: words[1])?.panel.project
            else { throw CommandError("which project, and which tab") }
            project.choose(tab)
            return ""
        case "quit" where ProcessInfo.processInfo.environment["WHIR_BACKGROUND"] != nil:
            keepsTerminals = words.last?.hasSuffix("keep")
            if words.last == "decide-keep" { return "" }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
            return tabs.runningPrograms.joined(separator: " ")
        case "develop-close":
            tabs.current?.close()
            return ""
        case "updates":
            let updates = Updates.shared
            switch words.dropFirst().first {
            case "check": await updates.check()
            case "due": await updates.checkIfDue()
            case "off": updates.isAutomatic = false
            case "on": updates.isAutomatic = true
            default: break
            }
            return "available: \(updates.available ?? "none"), problem: \(updates.problem ?? "none"), checked: \(updates.lastCheck != nil)"
        case "document":
            guard words.count == 3, let panel = tabs.find(pane: words[1])?.panel, let page = panel.reader?.page ?? panel.project?.page
            else { throw CommandError("which document, and what to run") }
            return try await page.inspect(words[2])
        case "frames": return "content=\(window.contentView!.bounds)\nhost=\(tabs.bounds)\n" + tabs.dumpFrames
        case "vt": return tabs.current?.focused?.terminal?.diagnostics ?? "no terminal"
        default: return nil
        }
    }

    // MARK: - Actions

    @objc private func splitRight(_ sender: Any?) { tabs.front?.split(axis: .horizontal) }
    @objc private func splitDown(_ sender: Any?) {
        tabs.front?.split(axis: .vertical)
    }
    @objc private func closePanel(_ sender: Any?) {
        // ⌘W closes whatever is in front, and that may be Settings.
        if let front = NSApp.keyWindow, front !== window, front !== DropDown.shared.panel { front.performClose(sender) }
        else if tabs.front != nil { tabs.closePaneAsking() }
        // Held down, it stops at the start page rather than going on to quit.
        else if NSApp.currentEvent?.type != .keyDown || NSApp.currentEvent?.isARepeat == false { window.performClose(sender) }
    }
    @objc private func zoomPanel(_ sender: Any?) {
        if let session = tabs.front, let panel = session.focused { session.toggleZoom(panel) }
    }
    @objc private func detachPanel(_ sender: Any?) {
        if let session = tabs.front, let panel = session.focused { tabs.detach(panel, from: session) }
    }
    @objc private func find(_ sender: Any?) { tabs.front?.focused?.showFind() }
    @objc private func findEverywhere(_ sender: Any?) { tabs.toggleSearch() }
    @objc private func saveLayout(_ sender: Any?) { tabs.saveSessionAsLayout() }
    private lazy var layoutsMenu = LayoutsMenu { [weak self] in self?.tabs }
    private lazy var shellsMenu = ShellsMenu { [weak self] in self?.tabs }
    @objc private func findOlder(_ sender: Any?) { tabs.front?.focused?.findNext(older: true) }
    @objc private func findNewer(_ sender: Any?) { tabs.front?.focused?.findNext(older: false) }
    @objc private func showSettings(_ sender: Any?) { SettingsWindow.shared.show() }
    /// Settings shows how it goes.
    @objc private func checkForUpdates(_ sender: Any?) {
        SettingsWindow.shared.show(page: .behavior)
        Task { await Updates.shared.check() }
    }
    @objc private func showWelcome(_ sender: Any?) { tabs.showWelcome() }
    @objc private func openBrowser(_ sender: Any?) {
        guard let session = tabs.front else {
            tabs.addSession(BrowserView(url: nil, directory: nil), to: tabs.activeWorkspace, show: true)
            return
        }
        session.split(axis: .horizontal, content: BrowserView(url: nil, directory: session.focused?.content.workingDirectory))
    }
    @objc private func newWorktree(_ sender: Any?) { tabs.newWorktree() }
    @objc private func finishWorktree(_ sender: Any?) { tabs.finishWorktree() }
    @objc private func showProject(_ sender: Any?) { tabs.openProject() }
    @objc private func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.directoryURL = tabs.front?.focused?.content.workingDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let url = panel.url, let tabs = self?.tabs else { return }
            if let session = tabs.front, let focused = session.focused {
                session.show(file: url, beside: focused)
            } else {
                tabs.addSession(ReaderView(file: url, directory: url.deletingLastPathComponent().path), to: tabs.activeWorkspace, show: true)
            }
        }
    }
    @objc private func showAgents(_ sender: Any?) { tabs.showAgents() }
    @objc private func connectToComputer(_ sender: Any?) { tabs.chooseComputer() }
    @objc func showPalette(_ sender: Any?) { tabs.togglePalette() }
    @objc private func goToWaiting(_ sender: Any?) { if tabs.revealWaiting() == nil { NSSound.beep() } }
    @objc private func browserAddress(_ sender: Any?) { tabs.front?.focused?.browser?.editAddress() }
    @objc private func browserReload(_ sender: Any?) { tabs.front?.focused?.browser?.reload(sender) }
    @objc private func browserBack(_ sender: Any?) {
        tabs.front?.focused?.browser?.goBack(sender)
        tabs.front?.focused?.reader?.goBack()
        tabs.front?.focused?.project?.goBack()
    }
    @objc private func browserForward(_ sender: Any?) {
        tabs.front?.focused?.browser?.goForward(sender)
        tabs.front?.focused?.reader?.goForward()
    }
    @objc private func focusLeft(_ sender: Any?) { tabs.front?.focus(direction: .left) }
    @objc private func focusRight(_ sender: Any?) { tabs.front?.focus(direction: .right) }
    @objc private func focusUp(_ sender: Any?) {
        tabs.front?.focus(direction: .up)
    }
    @objc private func focusDown(_ sender: Any?) { tabs.front?.focus(direction: .down) }
    @objc private func newTab(_ sender: Any?) { tabs.addSession() }
    @objc private func closeTab(_ sender: Any?) { tabs.closeSessionAsking() }
    @objc private func reopenClosed(_ sender: Any?) { if !tabs.reopenClosed() { NSSound.beep() } }
    @objc private func nextTab(_ sender: Any?) { tabs.selectNext() }
    @objc private func previousTab(_ sender: Any?) { tabs.selectNext(by: -1) }
    @objc func goToSession(_ sender: NSMenuItem) { tabs.select(workspace: tabs.activeWorkspace, session: sender.tag) }
    @objc private func clearScreen(_ sender: Any?) { tabs.front?.focused?.terminal?.clear() }
    @objc private func copyLastOutput(_ sender: Any?) { if tabs.front?.focused?.terminal?.copyLastOutput() != true { NSSound.beep() } }
    @objc private func olderCommand(_ sender: Any?) { tabs.front?.focused?.terminal?.goToCommand(older: true) }
    @objc private func newerCommand(_ sender: Any?) { tabs.front?.focused?.terminal?.goToCommand(older: false) }
    @objc private func bigger(_ sender: Any?) { resizeText(by: 1) }
    @objc private func smaller(_ sender: Any?) { resizeText(by: -1) }
    @objc private func actualSize(_ sender: Any?) { resizeText(by: nil) }

    /// A web page or a document is zoomed by itself. Anything else is terminal
    /// text, which has one size everywhere. Nil goes back to the usual size.
    private func resizeText(by step: Double?) {
        let panel = tabs.front?.focused
        if let web = panel?.browser?.web ?? panel?.reader?.page.web ?? panel?.project?.page.web {
            web.pageZoom = step.map { min(max(web.pageZoom + $0 * 0.1, 0.5), 3) } ?? 1
        } else {
            let sizes = Preferences.textSizes
            let size = step.map { min(max(Preferences.textSize + $0, sizes.lowerBound), sizes.upperBound) } ?? Preferences.defaultTextSize
            if size != Preferences.textSize { Preferences.textSize = size }
        }
    }
    @objc private func newWorkspace(_ sender: Any?) { tabs.addWorkspace() }
    @objc private func toggleSidebar(_ sender: Any?) { tabs.toggleSidebar() }

    // MARK: - Screenshot hook

    @MainActor
    private func capture(to path: String) async {
        guard let content = window.contentView else { return }
        let view = content.superview ?? content
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)

        // AppKit sees neither Metal nor web content, so each panel is asked for
        // its own picture and drawn into the capture where it sits.
        var pictures: [(view: NSView, image: NSImage, size: NSSize)] = []
        for panel in (tabs.current?.allPanels() ?? []) where !panel.isHiddenOrHasHiddenAncestor {
            if let terminal = panel.terminal, let image = terminal.snapshotImage() {
                let scale = window.backingScaleFactor
                pictures.append((terminal, image, NSSize(width: image.size.width / scale, height: image.size.height / scale)))
            } else if let browser = panel.browser, let image = try? await browser.picture() {
                pictures.append((browser.web, image, image.size))
            } else if let page = panel.reader?.page ?? panel.project?.page, let image = try? await page.picture() {
                pictures.append((page.web, image, image.size))
            }
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        for picture in pictures {
            let frame = picture.view.convert(picture.view.bounds, to: nil)
            NSGraphicsContext.saveGraphicsState()
            // Inset past the rounded corners and the focus edge.
            NSBezierPath(rect: frame.insetBy(dx: 4, dy: 4)).addClip()
            picture.image.draw(in: NSRect(
                x: frame.minX, y: frame.maxY - picture.size.height, width: picture.size.width, height: picture.size.height
            ))
            NSGraphicsContext.restoreGraphicsState()
        }
        // Whatever sits over a panel was just painted out.
        for panel in (tabs.current?.allPanels() ?? []) where !panel.isHiddenOrHasHiddenAncestor {
            for overlay in panel.subviews where overlay !== panel.content && overlay !== panel.header {
                guard let rep = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) else { continue }
                overlay.cacheDisplay(in: overlay.bounds, to: rep)
                rep.draw(
                    in: overlay.convert(overlay.bounds, to: nil), from: .zero,
                    operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil
                )
            }
        }
        for overlay in tabs.subviews where overlay is Popover || overlay is CommandPalette {
            guard let rep = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) else { continue }
            overlay.cacheDisplay(in: overlay.bounds, to: rep)
            // Beside the panes it is in the picture already.
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: tabs.content.convert(tabs.content.bounds, to: nil)).addClip()
            rep.draw(
                in: overlay.convert(overlay.bounds, to: nil), from: .zero,
                operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil
            )
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    private func scheduleScreenshot(to path: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            Task { @MainActor in
                await self?.capture(to: path)
                NSApp.terminate(nil)
            }
        }
    }

    // MARK: - Menu

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Jet")
        appMenu.addItem(withTitle: "About Jet", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        if Updates.shared.version != nil { add(appMenu, "Check for Updates…", #selector(checkForUpdates(_:)), "") }
        appMenu.addItem(.separator())
        add(appMenu, "Settings…", #selector(showSettings(_:)), ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Jet", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
            .keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Jet", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        add(fileMenu, "Command Palette", #selector(showPalette(_:)), "k")
        add(fileMenu, "New Session", #selector(newTab(_:)), "t")
        fileMenu.addItem(withTitle: "New Session With", action: nil, keyEquivalent: "").submenu = shellsMenu.menu
        add(fileMenu, "Connect to Computer…", #selector(connectToComputer(_:)), "k", [.command, .shift])
        add(fileMenu, "New Workspace", #selector(newWorkspace(_:)), "n", [.command, .shift])
        add(fileMenu, "New Agent in a Worktree…", #selector(newWorktree(_:)), "n", [.command, .option])
        add(fileMenu, "Finish Worktree…", #selector(finishWorktree(_:)), "")
        add(fileMenu, "Close Session", #selector(closeTab(_:)), "W", [.command, .shift])
        add(fileMenu, "Reopen Closed Pane", #selector(reopenClosed(_:)), "T", [.command, .shift])
        fileMenu.addItem(.separator())
        add(fileMenu, "Save Session as Layout…", #selector(saveLayout(_:)), "")
        fileMenu.addItem(withTitle: "Layouts", action: nil, keyEquivalent: "").submenu = layoutsMenu.menu
        fileMenu.addItem(.separator())
        add(fileMenu, "Open File…", #selector(openDocument(_:)), "o")
        add(fileMenu, "Toggle Sidebar", #selector(toggleSidebar(_:)), "\\", [.command])
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let paneItem = NSMenuItem()
        let paneMenu = NSMenu(title: "Pane")
        add(paneMenu, "Split Right", #selector(splitRight(_:)), "d")
        add(paneMenu, "Split Down", #selector(splitDown(_:)), "D")
        add(paneMenu, "Show Project", #selector(showProject(_:)), "g", [.command, .option])
        add(paneMenu, "Open Browser", #selector(openBrowser(_:)), "b", [.command, .shift])
        paneMenu.addItem(.separator())
        add(paneMenu, "Expand Pane", #selector(zoomPanel(_:)), "\r", [.command, .shift])
        add(paneMenu, "Move Pane to New Session", #selector(detachPanel(_:)), "")
        add(paneMenu, "Close Pane", #selector(closePanel(_:)), "w")
        paneMenu.addItem(.separator())
        add(paneMenu, "Focus Left", #selector(focusLeft(_:)), String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.command, .option])
        add(paneMenu, "Focus Right", #selector(focusRight(_:)), String(UnicodeScalar(NSRightArrowFunctionKey)!), [.command, .option])
        add(paneMenu, "Focus Up", #selector(focusUp(_:)), String(UnicodeScalar(NSUpArrowFunctionKey)!), [.command, .option])
        add(paneMenu, "Focus Down", #selector(focusDown(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!), [.command, .option])
        paneMenu.addItem(.separator())
        add(paneMenu, "Show Agents", #selector(showAgents(_:)), "i", [.command, .shift])
        add(paneMenu, "Go to Waiting Agent", #selector(goToWaiting(_:)), "a", [.command, .shift])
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
        add(editMenu, "Find in Every Terminal…", #selector(findEverywhere(_:)), "f", [.command, .shift])
        add(editMenu, "Find Older", #selector(findOlder(_:)), "g")
        add(editMenu, "Find Newer", #selector(findNewer(_:)), "g", [.command, .shift])
        editMenu.addItem(.separator())
        add(editMenu, "Copy Last Output", #selector(copyLastOutput(_:)), "c", [.command, .shift])
        add(editMenu, "Clear Screen", #selector(clearScreen(_:)), "k", [.command, .option])
        editItem.submenu = editMenu
        main.addItem(editItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        add(viewMenu, "Bigger", #selector(bigger(_:)), "+")
        // ⌘+ without reaching for Shift.
        add(viewMenu, "Bigger", #selector(bigger(_:)), "=")
        viewMenu.items.last?.isHidden = true
        viewMenu.items.last?.allowsKeyEquivalentWhenHidden = true
        add(viewMenu, "Smaller", #selector(smaller(_:)), "-")
        add(viewMenu, "Actual Size", #selector(actualSize(_:)), "0")
        viewMenu.addItem(.separator())
        add(viewMenu, "Previous Command", #selector(olderCommand(_:)), String(UnicodeScalar(NSUpArrowFunctionKey)!))
        add(viewMenu, "Next Command", #selector(newerCommand(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!))
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        let browserItem = NSMenuItem()
        let browserMenu = NSMenu(title: "Browser")
        add(browserMenu, "Open Address…", #selector(browserAddress(_:)), "l")
        add(browserMenu, "Reload", #selector(browserReload(_:)), "r")
        add(browserMenu, "Back", #selector(browserBack(_:)), "[")
        add(browserMenu, "Forward", #selector(browserForward(_:)), "]")
        browserItem.submenu = browserMenu
        main.addItem(browserItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        add(windowMenu, "Next Session", #selector(nextTab(_:)), "]", [.command, .shift])
        add(windowMenu, "Previous Session", #selector(previousTab(_:)), "[", [.command, .shift])
        // Named and shown as the menu opens, for the sessions there are.
        for index in 0..<9 {
            add(windowMenu, "Session \(index + 1)", #selector(goToSession(_:)), "\(index + 1)")
            windowMenu.items.last?.tag = index
            windowMenu.items.last?.isHidden = true
            windowMenu.items.last?.allowsKeyEquivalentWhenHidden = true
        }
        windowMenu.delegate = self
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        let helpItem = NSMenuItem()
        let helpMenu = NSMenu(title: "Help")
        add(helpMenu, "Welcome to Jet", #selector(showWelcome(_:)), "")
        helpItem.submenu = helpMenu
        main.addItem(helpItem)
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = main
        Shortcuts.start()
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

extension AppDelegate: NSWindowDelegate {
    /// Closing the window quits, so it asks the same question first.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(sender)
        return false
    }

    /// The empty toolbar that holds the traffic lights would stay put in full
    /// screen, a solid bar over the top of every pane. It hides instead, and
    /// comes down with the menu bar when you point there.
    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposed: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
        proposed.union([.fullScreen, .autoHideMenuBar, .autoHideToolbar])
    }

    func windowWillEnterFullScreen(_ notification: Notification) { glass?.isSolid = true }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { glass?.isSolid = false }
    func windowDidEnterFullScreen(_ notification: Notification) { tabs.needsLayout = true }
    func windowDidExitFullScreen(_ notification: Notification) {
        glass?.isSolid = false
        tabs.needsLayout = true
    }

    private var glass: GlassView? { window.contentView as? GlassView }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        let sessions = tabs.workspaces[safe: tabs.activeWorkspace]?.sessions ?? []
        for item in menu.items where item.action == #selector(goToSession(_:)) {
            let session = sessions[safe: item.tag]
            item.isHidden = session == nil
            item.title = session?.focused?.content.title ?? ""
            item.state = session != nil && session === tabs.current ? .on : .off
        }
    }
}

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let browser = tabs.front?.focused?.browser, reader = tabs.front?.focused?.reader
        switch item.action {
        case #selector(browserAddress(_:)), #selector(browserReload(_:)): return browser != nil
        case #selector(browserBack(_:)): return browser?.web.canGoBack == true || reader?.canGoBack == true
            || tabs.front?.focused?.project?.canGoBack == true
        case #selector(browserForward(_:)): return browser?.web.canGoForward == true || reader?.canGoForward == true
        case #selector(zoomPanel(_:)):
            item.title = tabs.front?.zoomed == nil ? "Expand Pane" : "Shrink Pane"
            return tabs.front?.focused?.split != nil
        case #selector(detachPanel(_:)): return tabs.front?.focused?.split != nil
        case #selector(reopenClosed(_:)): return tabs.canReopen
        // In a text box these keys move the cursor.
        case #selector(olderCommand(_:)), #selector(newerCommand(_:)):
            return tabs.front?.focused?.terminal?.hasCommands == true && !((NSApp.keyWindow?.firstResponder as? NSTextView)?.isFieldEditor ?? false)
        case #selector(copyLastOutput(_:)): return tabs.front?.focused?.terminal?.hasCommands == true
        case #selector(clearScreen(_:)): return tabs.front?.focused?.terminal?.canClear == true
        case #selector(goToSession(_:)): return tabs.workspaces[safe: tabs.activeWorkspace]?.sessions[safe: item.tag] != nil
        case #selector(finishWorktree(_:)): return tabs.isInWorktree
        // With every pane closed there is nothing for these to act on.
        case #selector(splitRight(_:)), #selector(splitDown(_:)), #selector(saveLayout(_:)), #selector(newWorktree(_:)), #selector(showProject(_:)), #selector(closeTab(_:)), #selector(nextTab(_:)), #selector(previousTab(_:)),
             #selector(focusLeft(_:)), #selector(focusRight(_:)), #selector(focusUp(_:)), #selector(focusDown(_:)),
             #selector(find(_:)), #selector(findOlder(_:)), #selector(findNewer(_:)): return tabs.front != nil
        default: return true
        }
    }
}
