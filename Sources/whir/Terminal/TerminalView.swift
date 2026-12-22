import AppKit
import CoreText
import GhosttyVt
import Metal

/// The terminal surface. It owns the pty, the libghostty terminal and the input,
/// and hands drawing to a Metal layer: one instanced quad per background,
/// glyph, underline and cursor.
final class TerminalView: NSView, PaneContent {
    let session = TerminalSession()
    private(set) var ghostty: GhosttyVT?

    /// The program in the foreground, polled rather than pushed: it changes
    /// when a child takes the pty, not when bytes arrive.
    private(set) var program: String?
    private var programTimer: Timer?
    /// When the program was last seen to change, and the last title given.
    private var programSince = Date.distantPast
    private var given: (title: String, at: Date)?
    /// The editor that runs here in place of a shell, and the name of its file.
    /// Having no shell under it, it can't be told from one.
    var editor: (program: String, file: String)?
    /// What the running program calls itself. A title from before it started
    /// was the shell's, and outlives nobody.
    var programTitle: String? {
        guard program != nil else { return nil }
        // The program is noticed a moment after it starts.
        if let given, !given.title.isEmpty, given.at > programSince.addingTimeInterval(-1) { return given.title }
        return nil
    }

    /// The shell finished and this terminal has nothing left to show.
    var onExit: (() -> Void)?

    /// What the agent in here is up to, and a call when that changes.
    var activity: AgentActivity? { records.summary }
    var onActivity: ((_ old: AgentActivity?, _ new: AgentActivity?) -> Void)?
    private var records = AgentRecords()
    /// When `activity` last changed state, to say how long it has been at it.
    private(set) var activitySince = Date()
    /// The program in here reports its state, so `activity` can be trusted.
    var isReporting: Bool { records.isReporting }

    // Being driven by commands: see TerminalView+Control.
    /// What commands call the panel this is in. The shell is told, so a command
    /// run in here knows where it is.
    var paneID: String?
    /// Where its keeper writes down what it prints. Set before it starts.
    var log: String?
    /// Commands following along.
    var followers: [UUID: (ArraySlice<UInt8>) -> Void] = [:]
    /// Input waiting for the shell to be ready for it.
    var pending: [() -> Void] = []
    var isReady = false
    var lastOutput = Date()
    /// How the last command ended, if the shell says. Nil once another is sent.
    var exitCode: Int32?
    var commandEnded: Date?
    /// The conversation of the agent in front, to open again after a restart.
    var conversation: Conversation?
    private var reported: [Resume] = []
    /// Where commands are on the screen that is about to come back.
    private var earlierCommands: [CommandMark.Saved] = []
    private var wasAtPrompt = false
    private var wasIn: String?
    /// The shell it runs, when that isn't the one in Settings.
    let shellPath: String?
    private var lastResume: (resume: Resume, seen: Date)?
    /// How to start the program in here again, if it has said. For a moment
    /// after it ends too: a restart stops programs before it stops Jet.
    var resume: Resume? {
        if let running = reported.filter(\.isRunning).max(by: { $0.time < $1.time }) { lastResume = (running, Date()) }
        guard let lastResume, reported.contains(lastResume.resume), Date().timeIntervalSince(lastResume.seen) < 2 else { return nil }
        return lastResume.resume
    }
    /// What a pane that was closed showed, to put back before its new shell
    /// starts.
    var earlier: [UInt8]?

    private var started = false
    private(set) var cellW: CGFloat = 8
    private(set) var cellH: CGFloat = 16
    private var ascent: CGFloat = 12
    private var cols = 80
    private var rows = 24

    /// Wide enough for a command mark with 3 points either side of it.
    let padX: CGFloat = 16
    let padY: CGFloat = 12

    private let metalLayer = CAMetalLayer()
    private var surface: MetalSurface?
    private var renderScheduled = false
    /// Something has changed since the last frame that could be shown.
    private var isBehind = false
    /// The program is drawing its next screen, so the last one stays up.
    private var isHeld = false
    private var holds = 0
    private var lastFill = Date.distantPast
    private var awaitsFrame = false
    private var sightObservers: [(center: NotificationCenter, observer: NSObjectProtocol)] = []
    /// The last frame, kept for questions about what is where.
    private(set) var snapshot = GridSnapshot()

    // Typing: see TerminalView+Keyboard.
    /// The word an input method is still putting together.
    var marked = ""
    /// Text produced by the key being handled, or nil outside `keyDown`.
    var typed: [String]?

    // The pointer: see TerminalView+Pointer.
    enum Press {
        case program, selection, link(TerminalLink)
    }
    /// What the left button is doing while it is down.
    var press: Press?
    var autoscroll: Timer?
    var wheel: CGFloat = 0
    var hoveredLink: TerminalLink?
    var pointerShape = NSCursor.iBeam

    private var textObserver: NSObjectProtocol?
    private let scrollThumb = CALayer()
    private let progressBar = ProgressLine()
    private var progress: TerminalProgress? { didSet { if progress != oldValue { placeProgress() } } }
    /// Beside each command on screen: filled if it worked, a red bar if not.
    private var commandDots: [CommandDot] = []
    private var scrollThumbTimer: Timer?
    private var search: TerminalSearch?
    /// How the search is going: the selected match and how many there are.
    var onSearch: ((_ current: Int?, _ total: Int) -> Void)?

    /// Where the shell starts. Nil is the home folder.
    private let directory: String?
    /// The computer its shell is on. Nil is this one.
    let host: RemoteHost?
    /// What its shell goes by there, in tmux.
    let far: String
    /// That computer doesn't take commands, so it only gets a plain shell.
    private var isPlain = false
    /// Ended here while nobody could say so there.
    private var ending: [String] = []
    /// Reading what programs print, which is when the terminal answers them.
    private var isReading = false
    /// The connection to it ended before its shell did.
    private(set) var isCutOff = false
    /// It ended without getting to a prompt.
    private var wasRefused = false
    /// A shell that is still running from before, to go back to.
    private let resumes: String?
    /// The program in front asked for a notification.
    var onNotification: ((_ title: String, _ body: String) -> Void)?
    /// A command that ran for a while is over.
    var onLongCommand: ((LongCommand) -> Void)?
    /// The command running now, if the shell says when it starts one.
    private var command: (started: Date, program: String?)?
    /// What runs in it, as far as can be told. On a box ssh is always there,
    /// so it goes by the marks: a command between starting and ending.
    var busyWith: String? {
        if let editor { return editor.program }
        guard host?.box != nil else { return session.foregroundProgram() }
        return command == nil ? nil : "a command"
    }
    /// What you said when the program in front asked to read the clipboard, for
    /// as long as it runs.
    var clipboardAnswer: (program: pid_t, allowed: Bool)?
    var isAskingAboutClipboard = false
    /// Show a page in a panel beside this one.
    var onOpenPage: ((URL) -> Void)?
    /// This terminal took the keyboard.
    var onFocus: (() -> Void)?

    init(directory: String?, resuming shell: String? = nil, host: RemoteHost? = nil, far: String? = nil, shellPath: String? = nil) {
        self.directory = host == nil ? directory : nil
        self.shellPath = host == nil ? shellPath : nil
        self.host = host
        self.far = far.flatMap { TmuxLink.isName($0) ? $0 : nil } ?? Keeping.newName()
        resumes = shell
        super.init(frame: .zero)
        wantsLayer = true
        registerForDraggedTypes([.fileURL, .string])
        layer?.backgroundColor = Theme.current.pane.cgColor

        if let device = MTLCreateSystemDefaultDevice(), let created = MetalSurface(device: device) {
            surface = created
            metalLayer.device = device
            metalLayer.framebufferOnly = true
            // Core Animation would otherwise ease every resize over a quarter
            // second, and the text would trail behind its own pane.
            let still = NSNull()
            metalLayer.actions = ["bounds": still, "position": still, "contents": still, "contentsScale": still]
            metalLayer.isOpaque = true
            metalLayer.contentsScale = window?.backingScaleFactor ?? 2
            layer?.addSublayer(metalLayer)
        }
        scrollThumb.cornerRadius = 3
        scrollThumb.opacity = 0
        layer?.addSublayer(scrollThumb)
        progressBar.isHidden = true
        progressBar.zPosition = 1
        layer?.addSublayer(progressBar)

        session.isRemote = host != nil
        use(GhosttyVT(cols: 80, rows: 24))

        session.onResumes = { [weak self] in self?.reported = $0 }
        session.onState = { [weak self] state in
            guard let self, !state.isFresh else { return }
            self.reported = state.resumes ?? []
            self.earlierCommands = state.commands ?? []
            self.wasAtPrompt = state.isAtPrompt ?? false
            self.wasIn = state.folder
            self.records = state.records
            self.exitCode = state.exitCode
            self.commandEnded = state.commandEnded.map(Date.init(timeIntervalSince1970:))
            self.given = state.title.map { ($0, Date()) }
            self.isReady = true
            let waiting = self.pending
            self.pending = []
            waiting.forEach { $0() }
        }
        session.onScreen = { [weak self] saved in
            guard let self, let back = GhosttyVT(cols: self.cols, rows: self.rows, saved: saved) else { return false }
            back.restoreCommands(self.earlierCommands)
            back.isAtPrompt = self.wasAtPrompt
            if back.folder == nil { back.folder = self.wasIn }
            self.earlierCommands = []
            self.use(back)
            return true
        }
        session.onPlainScreen = { [weak self] text in
            guard let self, let back = GhosttyVT(cols: self.cols, rows: self.rows) else { return }
            back.write(text)
            self.use(back)
        }
        session.onLost = { [weak self] hadStarted in
            if hadStarted, self?.host != nil { self?.cutOff(); return }
            let reason = hadStarted ? "This terminal stopped unexpectedly." : self?.host != nil ? "ssh could not start." : "The shell could not start."
            self?.ghostty?.write(ArraySlice("\r\n\(reason)\r\n".utf8))
            self?.requestRender()
        }
        session.onOutput = { [weak self] chunk in
            guard let self else { return }
            self.lastOutput = Date()
            self.isReading = true
            self.ghostty?.write(chunk)
            self.isReading = false
            self.followers.values.forEach { $0(chunk) }
            self.requestRender()
        }
        session.onBegin = { [weak self] in
            guard let self, let host = self.host else { return }
            Preferences.leftBehind[host.destination]?.removeAll(where: self.ending.contains)
        }
        session.onExit = { [weak self] status, uptime in
            guard let self else { return }
            if self.host != nil {
                // ssh says 255 when it is the one that failed. One that never
                // got to a prompt has something to say too, such as GitHub's greeting.
                let code = status & 0x7f == 0 ? (status >> 8) & 0xff : 255
                let hasRefused = (self.ghostty?.text(lastRows: nil) ?? "").contains("PTY allocation request failed")
                if self.usesTmux, self.session.place == .nowhere, code != 255 || hasRefused {
                    self.isPlain = true
                    self.ghostty?.write(ArraySlice("\u{1b}[H\u{1b}[2J\u{1b}[3J".utf8))
                    return self.connect()
                }
                return code == 255 || code != 0 && !self.isReady ? self.cutOff() : self.onExit?() ?? ()
            }
            // A shell that fails the moment it starts is a broken setup, not
            // someone typing `exit`. Keep the panel so the reason stays readable.
            if status != 0, uptime < 1 {
                self.ghostty?.write(ArraySlice("\r\nThe shell could not start.\r\n".utf8))
                self.requestRender()
            } else {
                self.onExit?()
            }
        }
        watchForSight()
        invalidateMetrics()
        textObserver = NotificationCenter.default.addObserver(
            forName: Preferences.textChanged, object: nil, queue: nil
        ) { [weak self] _ in self?.invalidateMetrics() }
    }

    /// Draw this terminal from now on.
    private func use(_ terminal: GhosttyVT?) {
        terminal?.hearOwnSequences()
        search = nil
        ghostty = terminal
        ghostty?.resize(cols: cols, rows: rows, cellWidth: UInt32(cellW * scale), cellHeight: UInt32(cellH * scale))
        ghostty?.setColors(Theme.current)
        ghostty?.onWritePty = { [weak self] bytes in
            // Device status reports, mode queries, XTVERSION: the answers that
            // make a terminal look like a terminal to a program.
            // tmux has answered already.
            guard let self, !(self.isReading && self.session.place == .tmux) else { return }
            self.session.write(Array(bytes))
        }

        ghostty?.onAgentReport = { [weak self] report in self?.updateRecords { $0.apply(report) } }
        ghostty?.onPrompt = { [weak self] in
            // A program that died partway can't take its bar away itself.
            self?.progress = nil
            self?.updateRecords { $0.programEnded() }
        }
        progress = nil
        ghostty?.onProgress = { [weak self] progress in self?.progress = progress }
        ghostty?.onTitle = { [weak self] title in self?.given = (title, Date()) }
        ghostty?.onCommandStart = { [weak self] in self?.command = (Date(), nil) }
        ghostty?.onCommandEnd = { [weak self] code in
            guard let self else { return }
            self.progress = nil
            self.exitCode = code
            self.commandEnded = Date()
            guard let command = self.command else { return }
            self.command = nil
            let seconds = Date().timeIntervalSince(command.started)
            guard seconds >= LongCommand.least else { return }
            let ended = LongCommand(program: command.program, seconds: seconds, exitCode: code)
            DispatchQueue.main.async { [weak self] in self?.onLongCommand?(ended) }
        }
        isHeld = false
        ghostty?.onHold = { [weak self] held in self?.hold(held) }
        ghostty?.onCopy = { contents in Self.copy(contents) }
        ghostty?.clipboardText = { Self.clipboardText }
        // These come while the terminal is still reading, so react after it.
        ghostty?.onClipboardQuestion = { [weak self] question in DispatchQueue.main.async { self?.asked(question) } }
        ghostty?.onNotification = { [weak self] title, body in DispatchQueue.main.async { self?.onNotification?(title, body) } }
        requestRender()
    }

    /// Programs that redraw a lot ask for this, so half a screen never shows.
    private func hold(_ held: Bool) {
        isHeld = held
        holds += 1
        guard held else { return requestRender() }
        // What is finished so far, which may have come in the same breath and
        // not been drawn yet. Not for every one of a flood of them.
        if search == nil, Date().timeIntervalSince(lastFill) > 0.008 { updateSnapshot() }
        // One that never lets go must not freeze the pane.
        let this = holds
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.isHeld, self.holds == this else { return }
            self.isHeld = false
            self.requestRender()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    deinit {
        textObserver.map(NotificationCenter.default.removeObserver)
        for (center, observer) in sightObservers { center.removeObserver(observer) }
        programTimer?.invalidate()
        autoscroll?.invalidate()
        scrollThumbTimer?.invalidate()
    }

    // MARK: - Geometry

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    private func invalidateMetrics() {
        let size = CGFloat(Preferences.textSize)
        let font = Fonts.terminal(size: size)
        let ctFont = font as CTFont
        ascent = CTFontGetAscent(ctFont)
        cellH = Fonts.lineHeight(font)

        var glyph = CGGlyph()
        var character: UniChar = 0x4d
        if CTFontGetGlyphsForCharacters(ctFont, &character, &glyph, 1) {
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(ctFont, .horizontal, &glyph, &advance, 1)
            cellW = advance.width
        }

        // Snap the cell to whole device pixels. A fractional cell width leaves
        // a sliver of background between every pair of quads, which shows up as
        // vertical streaks through solid blocks and prompt bars.
        let backing = scale
        if cellW > 0 {
            cellW = max(1, (cellW * backing).rounded()) / backing
        }
        cellH = max(1, (cellH * backing).rounded()) / backing

        surface?.rebuildAtlas(
            font: Fonts.terminal(size: size * scale),
            boldFont: Fonts.terminal(size: size * scale, bold: true),
            cellW: cellW,
            cellH: cellH,
            scale: scale
        )

        // Programs are told the size of a cell too, not only how many there are.
        recomputeGrid(cellChanged: true)
        requestRender()
    }

    private func recomputeGrid(cellChanged: Bool = false) {
        guard Animator.running == 0 else { return }
        let usableW = bounds.width - padX * 2
        let usableH = bounds.height - padY * 2
        let newCols = max(2, Int(usableW / cellW))
        let newRows = max(1, Int(usableH / cellH))
        guard cellChanged || newCols != cols || newRows != rows else { return }

        cols = newCols
        rows = newRows
        ghostty?.resize(
            cols: cols, rows: rows,
            cellWidth: UInt32(cellW * scale),
            cellHeight: UInt32(cellH * scale)
        )
        session.resize(gridSize)
        requestRender()
    }

    override func layout() {
        super.layout()
        metalLayer.frame = bounds
        startIfNeeded()
        recomputeGrid()
        requestRender()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        metalLayer.contentsScale = scale
        invalidateMetrics()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = Theme.current.pane.cgColor
        ghostty?.setColors(Theme.current)
        requestRender()
    }

    private var gridSize: Resize {
        Resize(cols: cols, rows: rows, cellWidth: Int(cellW * scale), cellHeight: Int(cellH * scale))
    }

    /// What finds this shell again later.
    var shell: String? { session.name ?? resumes }

    private func startIfNeeded() {
        if !started, Animator.running > 0 {
            // It may be another session that moves, which won't say when it ends.
            return Animator.whenStill { [weak self] in
                self?.needsLayout = true
                self?.layoutSubtreeIfNeeded()
            }
        }
        guard !started, bounds.width > 40, bounds.height > 40 else { return }
        started = true
        recomputeGrid()
        if let resumes {
            session.resume(resumes, gridSize)
        } else {
            if let earlier {
                ghostty?.write(earlier[...])
                self.earlier = nil
            }
            connect()
        }
        startProgramTimer()

        if let command = ProcessInfo.processInfo.environment["WHIR_RUN"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                self?.session.write(command + "\r")
            }
        }
    }

    var usesTmux: Bool { host != nil && host?.user != "git" && !isPlain && Preferences.keepsRemote }

    private func connect() {
        // A box that has stopped starts again first, if Settings allows.
        if let box = host?.box, Preferences.startsBoxesForPanes, Boxes.state(of: box) == nil, Boxes.all().contains(box) {
            ghostty?.write(ArraySlice("Starting box \(box)…\r\n".utf8))
            requestRender()
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let problem: String?
                do { _ = try Boxes.startAgain(box); problem = nil } catch let error as CommandError { problem = error.message } catch { problem = error.localizedDescription }
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let problem { self.ghostty?.write(ArraySlice("\(problem)\r\n".utf8)) }
                    self.open()
                    // A fresh shell, so back to the box's folder.
                    if problem == nil, let host = self.host, let start = Boxes.startLine(for: host) { self.run(start) }
                }
            }
            return
        }
        open()
    }

    private func open() {
        ending = host.flatMap { Preferences.leftBehind[$0.destination] } ?? []
        session.start(
            gridSize, program: shellPath, directory: directory, host: host, far: usesTmux ? (far, ending) : nil, shared: !wasRefused, variables: controlVariables, log: log
        )
        waitForPrompt()
    }

    /// The screen stays, to read what was on it, and Return connects again.
    private func cutOff() {
        isCutOff = true
        wasRefused = !isReady && !usesTmux
        isReady = false
        let screen = ghostty?.isFullScreen == true ? "\u{1b}[?1049l" : ""
        // Whatever ran over there had no chance to put the terminal back.
        let reset = screen + "\u{1b}[<99u\u{1b}[!p\u{1b}[?1000;1002;1003;1004;1006;2004;2026l\u{1b}[?25h\u{1b}[0m"
        let say = { [weak self] (boxStopped: Bool) in
            guard let self, self.isCutOff else { return }
            // A box that stopped took what ran in it along.
            let goesOn = self.session.place == .tmux && !boxStopped
            let what = boxStopped ? "Box \(self.host?.shown ?? "") stopped." : "Not connected to \(self.host?.destination ?? "")."
            self.ghostty?.write(ArraySlice("\(reset)\r\n\(what)\(goesOn ? " What was running there still is.\r\n" : " ")Press Return to connect.\r\n".utf8))
            self.requestRender()
        }
        if let box = host?.box {
            // The connection drops a moment before the box is gone.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { say(Boxes.state(of: box) == nil) }
        } else {
            say(false)
        }
        updateRecords { $0.programEnded() }
        requestRender()
    }

    /// False if there is nothing to connect again.
    func reconnect() -> Bool {
        guard isCutOff else { return false }
        isCutOff = false
        exitCode = nil
        given = nil
        ghostty?.write(ArraySlice("\r\n".utf8))
        ghostty?.scrollToBottom()
        connect()
        requestRender()
        return true
    }

    private func startProgramTimer() {
        programTimer?.invalidate()
        let timer = Timer(timeInterval: 0.6, repeats: true) { [weak self] _ in
            guard let self else { return }
            let name = self.session.foregroundProgram().map { $0 == "ssh" ? self.host?.program ?? $0 : $0 }
            if let name { self.command?.program = name }
            guard name != self.program else { return }
            self.program = name
            self.programSince = Date()
            // Most shells never announce their prompt, so the shell taking the
            // terminal back is the other sign that the program is gone.
            if name == nil { self.updateRecords { $0.programEnded() } }
        }
        RunLoop.main.add(timer, forMode: .common)
        programTimer = timer
    }

    // MARK: - Agent status

    private func updateRecords(_ change: (inout AgentRecords) -> Void) {
        let old = records.summary
        change(&records)
        let new = records.summary
        if old?.state != new?.state { activitySince = Date() }
        if old != new { onActivity?(old, new) }
    }

    /// Someone has looked, so "finished" and "failed" have done their job.
    func markSeen() {
        updateRecords { $0.markSeen() }
        session.markSeen()
    }

    // MARK: - Rendering

    /// Coalesce every reason to redraw into one frame per run loop turn.
    private var isOnScreen: Bool {
        guard let window, window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor else { return false }
        let display = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        return CGDisplayIsAsleep(display ?? CGMainDisplayID()) == 0
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        catchUp()
    }

    private func catchUp() { if isBehind { requestRender() } }

    private func watchForSight() {
        let screens = NSWorkspace.shared.notificationCenter
        for (center, name) in [
            (NotificationCenter.default, NSWindow.didChangeOcclusionStateNotification), (NotificationCenter.default, NSWindow.didChangeScreenNotification),
            (screens, NSWorkspace.screensDidWakeNotification), (screens, NSWorkspace.sessionDidBecomeActiveNotification),
        ] {
            sightObservers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.catchUp() }))
        }
    }

    func requestRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.renderScheduled = false
            self?.render()
        }
    }

    private func render() {
        guard let surface, let ghostty else { return }
        ghostty.updateMouseSize(
            screenWidth: bounds.width * scale,
            screenHeight: bounds.height * scale,
            cellWidth: cellW * scale,
            cellHeight: cellH * scale,
            padLeft: padX * scale,
            padTop: padY * scale
        )
        let scale = self.scale
        metalLayer.contentsScale = scale
        metalLayer.frame = bounds

        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if metalLayer.drawableSize != size {
            metalLayer.drawableSize = size
        }

        if !isHeld { updateSnapshot() }
        placeScrollThumb()
        placeProgress()
        placeCommandDots()

        // Without a screen to show it on, asking for a frame can take a second,
        // and everything else in the app would wait: shells, agents, commands.
        isBehind = !isOnScreen
        if isBehind { return }

        surface.render(
            snapshot: snapshot,
            theme: Theme.current,
            metrics: MetalSurface.Metrics(
                cellW: cellW,
                cellH: cellH,
                padX: padX,
                padY: padY,
                scale: scale
            ),
            hasKeyboard: hasKeyboard,
            drawable: metalLayer,
            bounds: bounds
        )

        // Only while it can be seen: coming back on screen draws again, which
        // starts this up again too.
        if let next = ghostty.nextFrame, !awaitsFrame {
            awaitsFrame = true
            DispatchQueue.main.asyncAfter(deadline: .now() + next) { [weak self] in
                self?.awaitsFrame = false
                self?.requestRender()
            }
        }
    }

    /// The terminal's own contents, then everything Jet draws on top of them.
    private func updateSnapshot() {
        guard let ghostty else { return }
        // Searching may scroll to a match, so it goes before reading the grid.
        if let search {
            if search.advance() { requestRender() }
            onSearch?(search.current, search.total)
        }
        ghostty.fill(&snapshot)
        lastFill = Date()
        search?.highlight(in: &snapshot)
        if let link = hoveredLink {
            for (row, columns) in link.columns where row < snapshot.rows {
                for column in columns where column < snapshot.cols { snapshot[column, row].underline = .single }
            }
        }
        drawComposition(in: &snapshot)
    }

    // MARK: - Scroll position

    /// A thin marker while scrolling, gone shortly after.
    func showScrollThumb() {
        fadeScrollThumb(to: 1)
        scrollThumbTimer?.invalidate()
        let timer = Timer(timeInterval: 0.9, repeats: false) { [weak self] _ in self?.fadeScrollThumb(to: 0) }
        RunLoop.main.add(timer, forMode: .common)
        scrollThumbTimer = timer
    }

    private func fadeScrollThumb(to opacity: Float) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(opacity > 0 ? 0.08 : 0.3)
        scrollThumb.opacity = opacity
        CATransaction.commit()
    }

    private func placeScrollThumb() {
        guard let scroll = ghostty?.scroll else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        scrollThumb.isHidden = scroll.total <= scroll.visible
        guard !scrollThumb.isHidden else { return }
        let track = bounds.height - 12
        let height = max(28, track * CGFloat(scroll.visible) / CGFloat(scroll.total))
        let travel = CGFloat(scroll.offset) / CGFloat(scroll.total - scroll.visible)
        scrollThumb.frame = CGRect(x: bounds.width - 9, y: 6 + (track - height) * travel, width: 6, height: height)
        scrollThumb.backgroundColor = Theme.current.ink.withAlphaComponent(0.28).cgColor
    }

    private func placeProgress() {
        progressBar.show(progress, width: bounds.width, theme: Theme.current)
    }

    private func placeCommandDots() {
        let marks = ghostty?.commandsInView ?? []
        guard !marks.isEmpty || commandDots.contains(where: { !$0.isHidden }) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while commandDots.count < marks.count {
            let dot = CommandDot()
            layer?.addSublayer(dot)
            commandDots.append(dot)
        }
        let scale = window?.backingScaleFactor ?? 2
        let size = min(10, (cellH * 0.62).rounded())
        for (index, dot) in commandDots.enumerated() {
            dot.isHidden = index >= marks.count
            guard let mark = marks[safe: index] else { continue }
            let middle = padY + (CGFloat(mark.row) + 0.5) * cellH
            dot.frame = CGRect(x: (padX - size) / 2, y: middle - size / 2, width: size, height: size)
            dot.show(mark.state, scale: scale)
        }
    }

    func frameOfCell(_ cell: GridPoint) -> NSRect {
        NSRect(x: padX + CGFloat(cell.x) * cellW, y: padY + CGFloat(cell.y) * cellH, width: cellW, height: cellH)
    }

    // MARK: - Search

    func look(for text: String) { look(for: text, newer: 0) }

    func look(for text: String, newer: Int) {
        if search == nil, let terminal = ghostty?.terminal { search = TerminalSearch(terminal: terminal) }
        search?.look(for: text, newer: newer)
        requestRender()
    }

    func selectMatch(older: Bool) {
        older ? search?.selectOlder() : search?.selectNewer()
        showScrollThumb()
        requestRender()
    }

    // MARK: - PaneContent

    var keyboardTarget: NSView { self }
    var workingDirectory: String? { session.workingDirectory() ?? boxFolder ?? directory }

    /// A box shares its folder at the same path, so where a shell in it is,
    /// inside that folder, is a folder on this Mac too.
    var boxFolder: String? {
        guard let box = host?.box, let here = farFolder, let shared = Boxes.sharedFolder(of: box),
              here == shared || here.hasPrefix(shared + "/") else { return nil }
        return here
    }
    /// The folder a shell on another computer is in, over there, if it said.
    var farFolder: String? { host == nil ? nil : ghostty?.folder }
    /// A running program is its name; an idle shell is the folder it sits in.
    var title: String {
        let folder = ((workingDirectory ?? "") as NSString).abbreviatingWithTildeInPath
        let name = (folder as NSString).lastPathComponent
        return host?.shown ?? editor?.file ?? program ?? (name.isEmpty ? session.shellName : name)
    }
    func shutDown() {
        // One that was never shown still has a shell to end.
        if !started, let resumes { session.resume(resumes, gridSize) }
        started = true
        // Told twice does no harm, and without a connection it isn't told at all.
        if let host, isCutOff || !session.isOver, session.place == .tmux || usesTmux { Preferences.leftBehind[host.destination, default: []].append(far) }
        session.terminate()
    }
    func settle() { needsLayout = true }

    func endSearch() {
        search = nil
        requestRender()
    }

    /// Typing goes here. Anywhere else the cursor is drawn hollow.
    var hasKeyboard: Bool {
        window?.isKeyWindow == true && window?.firstResponder === self
    }

    override func becomeFirstResponder() -> Bool {
        requestRender()
        onFocus?()
        return true
    }

    override func resignFirstResponder() -> Bool {
        requestRender()
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.removeObserver(self, name: name, object: nil)
            if let window {
                center.addObserver(self, selector: #selector(keyWindowChanged), name: name, object: window)
            }
        }
    }

    @objc private func keyWindowChanged(_ notification: Notification) { requestRender() }

    /// Dev only: the surface rendered offscreen, so we can see what Metal drew.
    func snapshotImage() -> NSImage? {
        guard let surface else { return nil }
        updateSnapshot()
        return surface.snapshot(
            snapshot: snapshot,
            theme: Theme.current,
            metrics: MetalSurface.Metrics(
                cellW: cellW, cellH: cellH, padX: padX, padY: padY, scale: scale
            ),
            hasKeyboard: hasKeyboard
        )
    }

    var diagnostics: String {
        guard let ghostty else { return "no terminal\n" }
        ghostty.fill(&snapshot)
        let sample = (0..<min(48, snapshot.cols)).map { x -> String in
            let cell = snapshot[x, 0]
            guard let scalar = Unicode.Scalar(cell.codepoint) else { return "?" }
            return String(Character(scalar))
        }.joined()
        return "grid=\(snapshot.cols)x\(snapshot.rows) cursor=\(snapshot.cursorX),\(snapshot.cursorY) "
            + "visible=\(snapshot.cursorVisible)\n"
            + "row0=[\(sample)]\n"
            + "\(ghostty.debugStats)\n"
    }
}

/// A command's mark in the left margin: a check in a blue circle once it
/// worked, a cross in a red one once it failed, a grey ring until then.
private final class CommandDot: CAShapeLayer {
    private let glyph = CAShapeLayer()
    private var shown: (GhosttyVT.MarkState, CGSize, NSColor, NSColor)?

    override init() {
        super.init()
        addSublayer(glyph)
        glyph.fillColor = nil
        glyph.lineCap = .round
        glyph.lineJoin = .round
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ state: GhosttyVT.MarkState, scale: CGFloat) {
        let theme = Theme.current
        let colour: NSColor = switch state {
        case .waiting: theme.tertiary.withAlphaComponent(0.75)
        case .worked: theme.worked
        case .failed: theme.failed
        }
        guard shown.map({ $0.0 != state || $0.1 != bounds.size || $0.2 != colour || $0.3 != theme.pane }) ?? true else { return }
        shown = (state, bounds.size, colour, theme.pane)
        contentsScale = scale
        glyph.contentsScale = scale
        let side = bounds.width
        glyph.frame = bounds
        glyph.strokeColor = theme.pane.cgColor
        glyph.lineWidth = max(1.2, side * 0.14)
        let line = max(1, side * 0.12)
        switch state {
        case .waiting:
            path = CGPath(ellipseIn: bounds.insetBy(dx: line / 2, dy: line / 2), transform: nil)
            (fillColor, strokeColor, lineWidth) = (nil, colour.cgColor, line)
            glyph.path = nil
        case .worked, .failed:
            path = CGPath(ellipseIn: bounds, transform: nil)
            (fillColor, strokeColor) = (colour.cgColor, nil)
            let mark = CGMutablePath()
            if state == .worked {
                mark.move(to: CGPoint(x: side * 0.29, y: side * 0.52))
                mark.addLine(to: CGPoint(x: side * 0.44, y: side * 0.67))
                mark.addLine(to: CGPoint(x: side * 0.72, y: side * 0.36))
            } else {
                let near = side * 0.34, far = side * 0.66
                mark.move(to: CGPoint(x: near, y: near))
                mark.addLine(to: CGPoint(x: far, y: far))
                mark.move(to: CGPoint(x: far, y: near))
                mark.addLine(to: CGPoint(x: near, y: far))
            }
            glyph.path = mark
        }
    }
}
