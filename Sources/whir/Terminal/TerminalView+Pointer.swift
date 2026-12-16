import AppKit
import GhosttyVt

// The pointer. A program that asks for the mouse gets it; otherwise it selects
// text. Holding Shift always selects, and holding ⌘ is for links.
extension TerminalView {
    /// Dragging here selects text. It must never carry the window along.
    override var mouseDownCanMoveWindow: Bool { false }

    /// Position in device pixels from the view's corner, which is how libghostty
    /// measures. It takes the padding off itself.
    private func position(of event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x * scale, y: point.y * scale)
    }

    /// The cell under the pointer, or the nearest one when it is outside.
    func cell(at event: NSEvent) -> GridPoint {
        let point = convert(event.locationInWindow, from: nil)
        return GridPoint(
            x: min(max(0, Int((point.x - padX) / cellW)), max(0, snapshot.cols - 1)),
            y: min(max(0, Int((point.y - padY) / cellH)), max(0, snapshot.rows - 1))
        )
    }

    private var geometry: PointerSelection.Geometry {
        .init(cols: snapshot.cols, cellWidth: cellW * scale, padLeft: padX * scale, height: bounds.height * scale)
    }

    private func programWantsMouse(_ event: NSEvent) -> Bool {
        ghostty?.tracksMouse == true && !event.modifierFlags.contains(.shift)
    }

    private func report(_ event: NSEvent, _ action: GhosttyMouseAction, _ button: GhosttyMouseButton?) {
        let point = position(of: event)
        let bytes = ghostty?.encodeMouse(
            action: action, button: button, x: point.x, y: point.y, mods: mods(for: event)
        ) ?? []
        if !bytes.isEmpty { session.write(bytes) }
    }

    // MARK: - Left button

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if hasMarkedText() { inputContext?.discardMarkedText(); unmarkText() }

        if event.modifierFlags.contains(.command), let link = link(at: cell(at: event)) {
            press = .link(link)
        } else if programWantsMouse(event) {
            press = .program
            report(event, GHOSTTY_MOUSE_ACTION_PRESS, GHOSTTY_MOUSE_BUTTON_LEFT)
        } else {
            press = .selection
            if event.modifierFlags.contains(.shift), ghostty?.hasSelection == true {
                // Shift-click stretches the selection you already have.
                drag(event)
            } else {
                ghostty?.pointer?.press(
                    at: cell(at: event), position: position(of: event),
                    time: event.timestamp, cellWidth: cellW * scale
                )
            }
            requestRender()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        switch press {
        case .program: report(event, GHOSTTY_MOUSE_ACTION_MOTION, GHOSTTY_MOUSE_BUTTON_LEFT)
        case .selection: drag(event)
        case .link, nil: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        autoscroll?.invalidate()
        autoscroll = nil
        switch press {
        case .program: report(event, GHOSTTY_MOUSE_ACTION_RELEASE, GHOSTTY_MOUSE_BUTTON_LEFT)
        case .selection: ghostty?.pointer?.release(at: cell(at: event))
        // Sliding off a link before letting go is how you change your mind.
        case let .link(link): if self.link(at: cell(at: event)) == link { open(link) }
        case nil: break
        }
        press = nil
    }

    private func drag(_ event: NSEvent) {
        guard let pointer = ghostty?.pointer else { return }
        let rectangle = event.modifierFlags.contains(.option)
        let position = position(of: event)
        let cell = cell(at: event)
        pointer.drag(to: cell, position: position, rectangle: rectangle, geometry: geometry)
        requestRender()

        // Held past the edge, nothing moves and no events arrive, so a timer
        // keeps the text coming.
        autoscroll?.invalidate()
        autoscroll = nil
        guard pointer.wantsAutoscroll else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self, let pointer = self.ghostty?.pointer else { return }
            pointer.autoscroll(at: cell, position: position, rectangle: rectangle, geometry: self.geometry)
            self.showScrollThumb()
            self.requestRender()
        }
        RunLoop.main.add(timer, forMode: .common)
        autoscroll = timer
    }

    // MARK: - Other buttons

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if programWantsMouse(event) { report(event, GHOSTTY_MOUSE_ACTION_PRESS, GHOSTTY_MOUSE_BUTTON_RIGHT) }
        else { super.rightMouseDown(with: event) }
    }

    override func rightMouseUp(with event: NSEvent) {
        if programWantsMouse(event) { report(event, GHOSTTY_MOUSE_ACTION_RELEASE, GHOSTTY_MOUSE_BUTTON_RIGHT) }
    }

    override func rightMouseDragged(with event: NSEvent) {
        if programWantsMouse(event) { report(event, GHOSTTY_MOUSE_ACTION_MOTION, GHOSTTY_MOUSE_BUTTON_RIGHT) }
    }

    override func otherMouseDown(with event: NSEvent) {
        if programWantsMouse(event) { report(event, GHOSTTY_MOUSE_ACTION_PRESS, GHOSTTY_MOUSE_BUTTON_MIDDLE) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if programWantsMouse(event) { report(event, GHOSTTY_MOUSE_ACTION_RELEASE, GHOSTTY_MOUSE_BUTTON_MIDDLE) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        if let link = link(at: cell(at: event)) {
            var choices = [("Open Link", #selector(openLink(_:)))]
            if link.address.lowercased().hasPrefix("http") { choices.append(("Open Link in Pane", #selector(openLinkInPane(_:)))) }
            choices.append(("Copy Link", #selector(copyLink(_:))))
            for (title, action) in choices {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = link.address
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        return menu
    }

    // MARK: - Moving

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil
        ))
    }

    override func mouseMoved(with event: NSEvent) {
        if programWantsMouse(event) { report(event, GHOSTTY_MOUSE_ACTION_MOTION, nil) }
        updateHover(at: cell(at: event), command: event.modifierFlags.contains(.command))
    }

    override func mouseExited(with event: NSEvent) { updateHover(at: nil, command: false) }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(point) else { return updateHover(at: nil, command: false) }
        updateHover(
            at: GridPoint(x: Int((point.x - padX) / cellW), y: Int((point.y - padY) / cellH)),
            command: event.modifierFlags.contains(.command)
        )
    }

    private func updateHover(at cell: GridPoint?, command: Bool) {
        let link = command ? cell.flatMap { self.link(at: $0) } : nil
        if link != hoveredLink {
            hoveredLink = link
            // A program can label a link anything, so say where it really goes.
            toolTip = link?.address
            requestRender()
        }
        let wanted: NSCursor = link != nil ? .pointingHand : (ghostty?.tracksMouse == true ? .arrow : .iBeam)
        if wanted != pointerShape {
            pointerShape = wanted
            window?.invalidateCursorRects(for: self)
        }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: pointerShape) }

    // MARK: - Wheel

    override func scrollWheel(with event: NSEvent) {
        guard let ghostty else { return }
        // A trackpad moves in points and a wheel in notches. Either way only
        // whole rows move, and the remainder waits for the next event.
        let delta = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas { wheel += delta / cellH }
        // Turned slowly, a wheel reports a fraction of a notch.
        else if delta != 0 { wheel += (delta > 0 ? max(1, delta) : min(-1, delta)) * 3 }
        let rows = Int(wheel)
        guard rows != 0 else { return }
        wheel -= CGFloat(rows)

        if programWantsMouse(event) {
            let button = rows > 0 ? GHOSTTY_MOUSE_BUTTON_FOUR : GHOSTTY_MOUSE_BUTTON_FIVE
            for _ in 0..<min(abs(rows), 20) { report(event, GHOSTTY_MOUSE_ACTION_PRESS, button) }
        } else if ghostty.wheelSendsArrows {
            let key = rows > 0 ? GHOSTTY_KEY_ARROW_UP : GHOSTTY_KEY_ARROW_DOWN
            let bytes = ghostty.encode(
                key: key, action: GHOSTTY_KEY_ACTION_PRESS, mods: 0, text: "", unshifted: nil, optionIsMeta: false
            )
            for _ in 0..<min(abs(rows), 20) { session.write(bytes) }
        } else {
            scroll { $0.scroll(rows: -rows) }
        }
    }

    func scroll(_ move: (GhosttyVT) -> Void) {
        guard let ghostty else { return }
        move(ghostty)
        showScrollThumb()
        requestRender()
    }
}
