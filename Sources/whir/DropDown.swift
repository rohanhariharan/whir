import AppKit
import Carbon.HIToolbox

/// A terminal that comes down over whatever app you are in, and goes away when
/// you press the same keys or click elsewhere. What runs in it carries on.
@MainActor
final class DropDown: NSObject, NSWindowDelegate {
    static let shared = DropDown()
    weak var tabs: TabHost?

    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private(set) var panel: NSPanel?
    private var isGoing = false
    private let isTest = ProcessInfo.processInfo.environment["WHIR_BACKGROUND"] != nil
    private static let heightKey = "whir.dropDown.height"

    /// Take the keys, or let go of them, as Settings says. False if another app
    /// has them.
    @discardableResult
    func listen() -> Bool {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        guard Preferences.dropsDown else { hide(); return true }
        guard !isTest, let code = Preferences.dropKeys.code else { return true }
        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { DropDown.shared.toggle() } }
                return noErr
            }, 1, &kind, nil, &handler)
        }
        let flags = Preferences.dropKeys.flags
        let modifiers = [(NSEvent.ModifierFlags.command, cmdKey), (.option, optionKey), (.control, controlKey), (.shift, shiftKey)]
            .reduce(0) { flags.contains($1.0) ? $0 | $1.1 : $0 }
        let id = EventHotKeyID(signature: 0x5748_4952, id: 1)
        return RegisterEventHotKey(UInt32(code), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &hotKey) == noErr
    }

    func toggle() {
        if let panel, panel.isVisible, !isGoing { hide() } else { show() }
    }

    func show() {
        guard let tabs else { return }
        let panel = panel ?? make()
        self.panel = panel
        isGoing = false
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? .main
        if let area = screen?.visibleFrame {
            let share = UserDefaults.standard.double(forKey: Self.heightKey)
            let height = (area.height * min(max(share > 0 ? share : 0.45, 0.2), 1)).rounded()
            panel.setFrame(NSRect(x: area.minX + 8, y: area.maxY - height - 8, width: area.width - 16, height: height), display: false)
        }
        let session = tabs.dropped ?? tabs.drop()
        if session.superview == nil, let glass = panel.contentView {
            session.frame = glass.bounds.insetBy(dx: 8, dy: 8)
            session.autoresizingMask = [.width, .height]
            glass.addSubview(session)
        }
        session.isHidden = false
        panel.alphaValue = isTest ? 1 : 0
        if isTest { panel.orderBack(nil) } else { panel.makeKeyAndOrderFront(nil) }
        session.layoutSubtreeIfNeeded()
        if let pane = session.focused { session.focus(pane) }
        session.markSeen()
        fade(to: 1)
    }

    func hide() {
        guard let panel, panel.isVisible, !isGoing else { return }
        isGoing = true
        fade(to: 0) { [weak self] in
            guard let self, self.isGoing else { return }
            self.isGoing = false
            panel.orderOut(nil)
        }
    }

    private func fade(to alpha: CGFloat, then: @escaping () -> Void = {}) {
        guard !isTest else { panel?.alphaValue = alpha; return then() }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            panel?.animator().alphaValue = alpha
        }, completionHandler: then)
    }

    private func make() -> NSPanel {
        // It takes the keyboard without bringing the rest of Whir forward.
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 400),
            styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.title = "Drop-Down Terminal"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(button)?.isHidden = true }
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isExcludedFromWindowsMenu = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.minSize = NSSize(width: 320, height: 160)
        panel.contentView = GlassView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
        panel.delegate = self
        return panel
    }

    func windowDidResignKey(_ notification: Notification) {
        // A question about something in here takes the keyboard for a moment.
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, !panel.isKeyWindow, panel.attachedSheet == nil, NSApp.modalWindow == nil else { return }
            self.hide()
        }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let panel, let area = panel.screen?.visibleFrame, area.height > 0 else { return }
        UserDefaults.standard.set(Double(panel.frame.height / area.height), forKey: Self.heightKey)
    }
}

extension Preferences {
    private static let dropsKey = "whir.dropDown", dropKeysKey = "whir.dropDown.keys"

    static var dropsDown: Bool {
        get { UserDefaults.standard.bool(forKey: dropsKey) }
        set { UserDefaults.standard.set(newValue, forKey: dropsKey) }
    }

    /// ⌥` unless you chose others. The key's place on the keyboard goes first,
    /// which is how macOS wants it.
    @MainActor static var dropKeys: Shortcuts.Keys {
        get {
            let parts = (UserDefaults.standard.string(forKey: dropKeysKey) ?? "").split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2, let code = UInt16(parts[0]), var keys = Shortcuts.Keys(saved: parts[1]) {
                keys.code = code
                return keys
            }
            var keys = Shortcuts.Keys(key: "`", flags: .option)
            keys.code = UInt16(kVK_ANSI_Grave)
            return keys
        }
        set { UserDefaults.standard.set(newValue.code.map { "\($0) \(newValue.saved)" }, forKey: dropKeysKey) }
    }
}
