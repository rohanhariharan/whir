import AppKit
import CoreText
import GhosttyVt
import Metal

/// The terminal surface. It owns the pty, the libghostty terminal and the input,
/// and hands drawing to a Metal layer: one instanced quad per background,
/// glyph, underline and cursor.
final class TerminalView: NSView {
    let session = TerminalSession()
    private var ghostty: GhosttyVT?

    /// The program in the foreground, polled rather than pushed: it changes
    /// when a child takes the pty, not when bytes arrive.
    private(set) var program: String?
    private var programTimer: Timer?

    /// The shell finished and this terminal has nothing left to show.
    var onExit: (() -> Void)?

    /// What the agent in here is up to, and a call when that changes.
    var activity: AgentActivity? { records.summary }
    var onActivity: ((_ old: AgentActivity?, _ new: AgentActivity?) -> Void)?
    private var records = AgentRecords()

    private var started = false
    private var cellW: CGFloat = 8
    private var cellH: CGFloat = 16
    private var ascent: CGFloat = 12
    private var cols = 80
    private var rows = 24

    private let padX: CGFloat = 14
    private let padY: CGFloat = 12

    private let metalLayer = CAMetalLayer()
    private var surface: MetalSurface?
    private var renderScheduled = false
    private var snapshot = GridSnapshot()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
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

        ghostty = GhosttyVT(cols: 80, rows: 24)
        ghostty?.setColors(Theme.current)
        ghostty?.onWritePty = { [weak self] bytes in
            // Device status reports, mode queries, XTVERSION: the answers that
            // make a terminal look like a terminal to a program.
            self?.session.write(Array(bytes))
        }

        ghostty?.onAgentReport = { [weak self] report in self?.updateRecords { $0.apply(report) } }
        ghostty?.onPrompt = { [weak self] in self?.updateRecords { $0.programEnded() } }

        session.onOutput = { [weak self] chunk in
            guard let self else { return }
            self.ghostty?.write(chunk)
            self.requestRender()
        }
        session.onExit = { [weak self] status, uptime in
            guard let self else { return }
            // A shell that fails the moment it starts is a broken setup, not
            // someone typing `exit`. Keep the panel so the reason stays readable.
            if status != 0, uptime < 1 {
                self.ghostty?.write(ArraySlice("\r\nThe shell could not start.\r\n".utf8))
                self.requestRender()
            } else {
                self.onExit?()
            }
        }
        invalidateMetrics()
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    deinit {
        programTimer?.invalidate()
    }

    // MARK: - Geometry

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    private func invalidateMetrics() {
        let font = Theme.current.font
        let ctFont = font as CTFont
        ascent = CTFontGetAscent(ctFont)
        let descent = CTFontGetDescent(ctFont)
        let leading = CTFontGetLeading(ctFont)
        // A little more than the font asks for: dense output stays readable.
        cellH = ceil((ascent + descent + leading) * 1.1)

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
            font: Fonts.mono(size: Theme.fontSize * scale),
            boldFont: Fonts.mono(size: Theme.fontSize * scale, bold: true),
            cellW: cellW,
            cellH: cellH,
            scale: scale
        )

        recomputeGrid()
        requestRender()
    }

    private func recomputeGrid() {
        guard Animator.running == 0 else { return }
        let usableW = bounds.width - padX * 2
        let usableH = bounds.height - padY * 2
        let newCols = max(2, Int(usableW / cellW))
        let newRows = max(1, Int(usableH / cellH))
        guard newCols != cols || newRows != rows else { return }

        cols = newCols
        rows = newRows
        ghostty?.resize(
            cols: cols, rows: rows,
            cellWidth: UInt32(cellW * scale),
            cellHeight: UInt32(cellH * scale)
        )
        session.resize(cols: cols, rows: rows)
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

    private func startIfNeeded() {
        guard !started, Animator.running == 0, bounds.width > 40, bounds.height > 40 else { return }
        started = true
        recomputeGrid()
        session.start(cols: cols, rows: rows)
        startProgramTimer()

        if let command = ProcessInfo.processInfo.environment["WHIR_RUN"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                self?.session.write(command + "\r")
            }
        }
    }

    private func startProgramTimer() {
        programTimer?.invalidate()
        let timer = Timer(timeInterval: 0.6, repeats: true) { [weak self] _ in
            guard let self else { return }
            let name = self.session.foregroundProgram()
            guard name != self.program else { return }
            self.program = name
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
        if old != new { onActivity?(old, new) }
    }

    /// Someone has looked, so "finished" and "failed" have done their job.
    func markSeen() {
        updateRecords { $0.markSeen() }
    }

    // MARK: - Rendering

    /// Coalesce every reason to redraw into one frame per run loop turn.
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

        ghostty.fill(&snapshot)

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
    }

    /// Typing goes here. Anywhere else the cursor is drawn hollow.
    var hasKeyboard: Bool {
        window?.isKeyWindow == true && window?.firstResponder === self
    }

    override func becomeFirstResponder() -> Bool {
        requestRender()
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
        guard let surface, let ghostty else { return nil }
        ghostty.fill(&snapshot)
        return surface.snapshot(
            snapshot: snapshot,
            theme: Theme.current,
            metrics: MetalSurface.Metrics(
                cellW: cellW, cellH: cellH, padX: padX, padY: padY, scale: scale
            ),
            hasKeyboard: hasKeyboard
        )
    }

    func snapshotImage(to path: String) {
        guard
            let image = snapshotImage(),
            let tiff = image.tiffRepresentation,
            let rep = NSBitmapImageRep(data: tiff),
            let data = rep.representation(using: .png, properties: [:])
        else { return }
        try? data.write(to: URL(fileURLWithPath: path))
    }

    /// Dev: encode a left press at the first cell and report the bytes.
    func debugMousePress() -> [UInt8] {
        ghostty?.updateMouseSize(
            screenWidth: bounds.width * scale,
            screenHeight: bounds.height * scale,
            cellWidth: cellW * scale,
            cellHeight: cellH * scale,
            padLeft: padX * scale,
            padTop: padY * scale
        )
        return ghostty?.encodeMouse(
            action: GHOSTTY_MOUSE_ACTION_PRESS,
            button: GHOSTTY_MOUSE_BUTTON_LEFT,
            x: 10,
            y: 10,
            mods: 0
        ) ?? []
    }

    func debugForceTracking() -> Int { ghostty?.debugTrackingMode() ?? -1 }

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

    // MARK: - Mouse

    /// Surface-space position in pixels, which is what the encoder wants.
    private func surfacePoint(_ event: NSEvent) -> (x: CGFloat, y: CGFloat) {
        let point = convert(event.locationInWindow, from: nil)
        return ((point.x - padX) * scale, (point.y - padY) * scale)
    }

    private func sendMouse(_ event: NSEvent, action: GhosttyMouseAction, button: GhosttyMouseButton) {
        window?.makeFirstResponder(self)
        let point = surfacePoint(event)
        let bytes = ghostty?.encodeMouse(
            action: action,
            button: button,
            x: point.x,
            y: point.y,
            mods: mods(for: event)
        ) ?? []
        if !bytes.isEmpty { session.write(bytes) }
    }

    override func mouseDown(with event: NSEvent) {
        sendMouse(event, action: GHOSTTY_MOUSE_ACTION_PRESS, button: GHOSTTY_MOUSE_BUTTON_LEFT)
    }

    override func mouseUp(with event: NSEvent) {
        sendMouse(event, action: GHOSTTY_MOUSE_ACTION_RELEASE, button: GHOSTTY_MOUSE_BUTTON_LEFT)
    }

    override func rightMouseDown(with event: NSEvent) {
        sendMouse(event, action: GHOSTTY_MOUSE_ACTION_PRESS, button: GHOSTTY_MOUSE_BUTTON_RIGHT)
    }

    override func rightMouseUp(with event: NSEvent) {
        sendMouse(event, action: GHOSTTY_MOUSE_ACTION_RELEASE, button: GHOSTTY_MOUSE_BUTTON_RIGHT)
    }

    override func mouseDragged(with event: NSEvent) {
        sendMouse(event, action: GHOSTTY_MOUSE_ACTION_MOTION, button: GHOSTTY_MOUSE_BUTTON_LEFT)
    }

    override func otherMouseDown(with event: NSEvent) {
        sendMouse(event, action: GHOSTTY_MOUSE_ACTION_PRESS, button: GHOSTTY_MOUSE_BUTTON_MIDDLE)
    }

    override func otherMouseUp(with event: NSEvent) {
        sendMouse(event, action: GHOSTTY_MOUSE_ACTION_RELEASE, button: GHOSTTY_MOUSE_BUTTON_MIDDLE)
    }

    override func scrollWheel(with event: NSEvent) {
        let up = event.scrollingDeltaY > 0
        let button: GhosttyMouseButton = up ? GHOSTTY_MOUSE_BUTTON_FOUR : GHOSTTY_MOUSE_BUTTON_FIVE
        sendMouse(event, action: GHOSTTY_MOUSE_ACTION_PRESS, button: button)
        sendMouse(event, action: GHOSTTY_MOUSE_ACTION_RELEASE, button: button)
    }

    // MARK: - Input

    override func keyDown(with event: NSEvent) {
        if let bytes = bytes(for: event) {
            session.write(bytes)
        } else {
            super.keyDown(with: event)
        }
    }

    private func mods(for event: NSEvent) -> GhosttyMods {
        var mods: GhosttyMods = 0
        let flags = event.modifierFlags
        if flags.contains(.shift) { mods |= 1 << 0 }
        if flags.contains(.control) { mods |= 1 << 1 }
        if flags.contains(.option) { mods |= 1 << 2 }
        if flags.contains(.command) { mods |= 1 << 3 }
        return mods
    }

    private func bytes(for event: NSEvent) -> [UInt8]? {
        if let special = event.specialKey, let key = Self.key(for: special) {
            let encoded = ghostty?.encode(key: key, mods: mods(for: event)) ?? []
            if !encoded.isEmpty { return encoded }
        }

        guard let characters = event.characters, !characters.isEmpty else { return nil }

        if event.modifierFlags.contains(.control) {
            return controlBytes(for: characters) ?? Array(characters.utf8)
        }

        if characters == "\u{1b}" { return [0x1b] }
        if characters == "\u{7f}" { return [0x7f] }
        return Array(characters.utf8)
    }

    private static func key(for special: NSEvent.SpecialKey) -> GhosttyKey? {
        switch special {
        case .upArrow: return GHOSTTY_KEY_ARROW_UP
        case .downArrow: return GHOSTTY_KEY_ARROW_DOWN
        case .leftArrow: return GHOSTTY_KEY_ARROW_LEFT
        case .rightArrow: return GHOSTTY_KEY_ARROW_RIGHT
        case .home: return GHOSTTY_KEY_HOME
        case .end: return GHOSTTY_KEY_END
        case .pageUp: return GHOSTTY_KEY_PAGE_UP
        case .pageDown: return GHOSTTY_KEY_PAGE_DOWN
        case .deleteForward: return GHOSTTY_KEY_DELETE
        case .tab: return GHOSTTY_KEY_TAB
        case .backTab: return GHOSTTY_KEY_TAB
        case .carriageReturn, .enter: return GHOSTTY_KEY_ENTER
        default: return nil
        }
    }

    private func controlBytes(for characters: String) -> [UInt8]? {
        guard let scalar = characters.unicodeScalars.first else { return nil }
        let value = scalar.value
        if (0x61...0x7a).contains(value) { return [UInt8(value - 0x60)] }
        if (0x41...0x5a).contains(value) { return [UInt8(value - 0x40)] }
        switch scalar {
        case "[": return [0x1b]
        case "\\": return [0x1c]
        case "]": return [0x1d]
        case "^": return [0x1e]
        case "_": return [0x1f]
        case " ": return [0x00]
        default: return nil
        }
    }
}
