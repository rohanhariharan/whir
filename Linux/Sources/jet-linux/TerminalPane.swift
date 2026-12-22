import CTerminal
import Foundation
import GhosttyVt
import Gtk
import GtkBackend
import SwiftCrossUI

/// One terminal: the Mac's engine, fed by a shell and drawn by GTK. The shell
/// is this window's own for now; keepers come next.
@MainActor
final class LiveTerminal {
    static let shared = LiveTerminal()

    private let vt = GhosttyVT(cols: 80, rows: 24)!
    private var snapshot = GridSnapshot()
    private var widget: UnsafeMutablePointer<GtkWidget>!

    // Jet's light theme, as in the Mac's Theme.swift.
    private static let ink: UInt32 = 0x1d1d1f, paper: UInt32 = 0xfdfcfa, cursor: UInt32 = 0x2f6bb0
    private static let named: [UInt32] = [
        0x2a2a2c, 0xb8372b, 0x3c7a2a, 0x8a6100, 0x2a62b8, 0x8a3fa8, 0x14757a, 0x6b6963,
        0x76746e, 0xc5402f, 0x43802f, 0x8f660a, 0x2f69c4, 0x9448b2, 0x1a7a7f, 0x55534e,
    ]

    private init() {
        setColors()
        vt.onWritePty = { [weak self] bytes in MainActor.assumeIsolated { self?.send(Array(bytes)) } }
    }

    private func setColors() {
        func rgb(_ v: UInt32) -> GhosttyColorRgb {
            let red = UInt8(v >> 16 & 0xff)
            let green = UInt8(v >> 8 & 0xff)
            let blue = UInt8(v & 0xff)
            return GhosttyColorRgb(r: red, g: green, b: blue)
        }
        // The xterm set: the 16 named, a 6x6x6 cube, then 24 greys.
        let steps: [UInt32] = [0, 95, 135, 175, 215, 255]
        var all: [UInt32] = Self.named
        for index in 0..<216 {
            let red: UInt32 = steps[index / 36]
            let green: UInt32 = steps[(index / 6) % 6]
            let blue: UInt32 = steps[index % 6]
            all.append(red << 16 | green << 8 | blue)
        }
        for index in 0..<24 {
            let grey = UInt32(8 + index * 10)
            all.append(grey << 16 | grey << 8 | grey)
        }
        var palette = all.map(rgb)
        var ink = rgb(Self.ink)
        var paper = rgb(Self.paper)
        var cursor = rgb(Self.cursor)
        ghostty_terminal_set(vt.terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, &palette)
        ghostty_terminal_set(vt.terminal, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &ink)
        ghostty_terminal_set(vt.terminal, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &paper)
        ghostty_terminal_set(vt.terminal, GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &cursor)
    }

    func makeWidget() -> UnsafeMutablePointer<GtkWidget> {
        let callbacks = JetCallbacks(
            key: { _, keyval, state in MainActor.assumeIsolated { LiveTerminal.shared.key(keyval, state) ? 1 : 0 } },
            text: { _, text in
                let bytes = Array(String(cString: text!).utf8)
                MainActor.assumeIsolated { LiveTerminal.shared.send(bytes) }
            },
            size: { _, cols, rows in MainActor.assumeIsolated { LiveTerminal.shared.resize(Int(cols), Int(rows)) } },
            output: { _, bytes, count in
                let printed = Array(UnsafeBufferPointer(start: bytes, count: count))
                MainActor.assumeIsolated { LiveTerminal.shared.print(printed) }
            }
        )
        widget = jet_terminal_new(callbacks, nil)
        return widget
    }

    private func send(_ bytes: [UInt8]) {
        jet_terminal_write(widget, bytes, bytes.count)
    }

    private func print(_ bytes: [UInt8]) {
        vt.write(bytes[...])
        draw()
    }

    private func resize(_ cols: Int, _ rows: Int) {
        vt.resize(cols: cols, rows: rows)
        draw()
    }

    /// Keys that mean something beyond the letter on them go through Ghostty's
    /// encoder, which knows what the program has asked for.
    private func key(_ keyval: UInt32, _ state: UInt32) -> Bool {
        let shift = state & 1 != 0, control = state & 4 != 0, alt = state & 8 != 0
        let special: [UInt32: GhosttyKey] = [
            0xff0d: GHOSTTY_KEY_ENTER, 0xff08: GHOSTTY_KEY_BACKSPACE, 0xff09: GHOSTTY_KEY_TAB,
            0xfe20: GHOSTTY_KEY_TAB, 0xff1b: GHOSTTY_KEY_ESCAPE, 0xffff: GHOSTTY_KEY_DELETE,
            0xff51: GHOSTTY_KEY_ARROW_LEFT, 0xff52: GHOSTTY_KEY_ARROW_UP,
            0xff53: GHOSTTY_KEY_ARROW_RIGHT, 0xff54: GHOSTTY_KEY_ARROW_DOWN,
            0xff50: GHOSTTY_KEY_HOME, 0xff57: GHOSTTY_KEY_END,
            0xff55: GHOSTTY_KEY_PAGE_UP, 0xff56: GHOSTTY_KEY_PAGE_DOWN,
        ]
        var key = special[keyval]
        var unshifted: Unicode.Scalar?
        if key == nil {
            guard control || alt, let lower = Unicode.Scalar(keyval >= 0x41 && keyval <= 0x5a ? keyval + 32 : keyval),
                  lower.value >= 32, lower.value < 127 else { return false }
            unshifted = lower
            switch lower {
            case "a"..."z": key = GhosttyKey(rawValue: GHOSTTY_KEY_A.rawValue + (lower.value - 97))
            case "0"..."9": key = GhosttyKey(rawValue: GHOSTTY_KEY_DIGIT_0.rawValue + (lower.value - 48))
            case " ": key = GHOSTTY_KEY_SPACE
            default: key = GHOSTTY_KEY_UNIDENTIFIED
            }
        }
        var mods: GhosttyMods = 0
        if shift { mods |= 1 }
        if control { mods |= 2 }
        if alt { mods |= 4 }
        send(vt.encode(
            key: key!, action: GHOSTTY_KEY_ACTION_PRESS, mods: mods,
            text: unshifted.map { String($0) } ?? "", unshifted: unshifted, optionIsMeta: true
        ))
        return true
    }

    private func draw() {
        guard widget != nil else { return }
        vt.fill(&snapshot)
        func color(_ value: SIMD4<Float>, or usual: UInt32) -> UInt32 {
            value.w == 0 ? usual : UInt32(value.x * 255) << 16 | UInt32(value.y * 255) << 8 | UInt32(value.z * 255)
        }
        let cells = snapshot.cells.map { cell -> JetCell in
            var fg = color(cell.fg, or: Self.ink), bg = color(cell.bg, or: Self.paper)
            if cell.inverse { swap(&fg, &bg) }
            return JetCell(
                codepoint: cell.codepoint, fg: fg, bg: bg, bold: cell.bold ? 1 : 0, italic: cell.italic ? 1 : 0,
                underline: cell.underline == .none ? 0 : 1, has_bg: cell.inverse || cell.bg.w != 0 ? 1 : 0
            )
        }
        jet_terminal_show(
            widget, cells, Int32(snapshot.cols), Int32(snapshot.rows), Int32(snapshot.cursorX), Int32(snapshot.cursorY),
            snapshot.cursorVisible ? 1 : 0, Self.paper, Self.cursor
        )
    }
}

struct TerminalPane: GtkWidgetRepresentable {
    func makeGtkWidget(context: Context) -> Gtk.Widget {
        Gtk.Widget(LiveTerminal.shared.makeWidget())
    }

    func updateGtkWidget(_ gtkWidget: Gtk.Widget, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
        ViewSize(proposal.width ?? 640, proposal.height ?? 400)
    }
}
