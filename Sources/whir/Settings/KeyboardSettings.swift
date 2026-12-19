import AppKit
import SwiftUI

struct KeyboardSettings: View {
    @State private var optionIsMeta = Preferences.optionIsMeta
    @State private var groups = ShortcutGroup.all()
    /// The one waiting for its new keys.
    @State private var recording: String?
    @State private var problem: String?
    @State private var dropsDown = Preferences.dropsDown

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $optionIsMeta) {
                    SettingLabel(
                        title: "Use Option as Meta",
                        detail: "For shortcuts such as ⌥B to move back a word. Option then stops typing accents and symbols."
                    )
                }
                .onChange(of: optionIsMeta) { _, value in Preferences.optionIsMeta = value }
            }
            Section {
                Toggle(isOn: $dropsDown) {
                    SettingLabel(
                        title: "Drop-down terminal",
                        detail: "Press the shortcut in any app to bring a terminal down over it, and again to put it away. Whir has to be open."
                    )
                }
                .onChange(of: dropsDown) { _, value in
                    Preferences.dropsDown = value
                    problem = DropDown.shared.listen() ? nil : "Another app has \(Preferences.dropKeys.text). Choose different keys."
                }
                if dropsDown {
                    row("Drop-down shortcut", id: "drop", keys: Preferences.dropKeys.text) { keys in
                        guard let keys else { return }
                        Preferences.dropKeys = keys
                        problem = DropDown.shared.listen() ? nil : "Another app has \(keys.text). Choose different keys."
                    }
                }
            }
            ForEach(groups) { group in
                Section(group.title) {
                    ForEach(group.shortcuts) { shortcut in
                        if let item = shortcut.item {
                            row(shortcut.title, id: shortcut.id, keys: shortcut.keys) { Shortcuts.set($0, for: item) }
                        } else {
                            LabeledContent(shortcut.title) { KeysText(keys: shortcut.keys) }
                        }
                    }
                }
            }
            if Shortcuts.isChanged {
                Section {
                    Button("Reset All Shortcuts") { Shortcuts.reset() }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Shortcuts.changed)) { _ in groups = ShortcutGroup.all() }
        .alert("Those keys can’t be used", isPresented: .constant(problem != nil)) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private func row(_ title: String, id: String, keys: String, set: @escaping (Shortcuts.Keys?) -> Void) -> some View {
        LabeledContent(title) {
            Button { recording = recording == id ? nil : id } label: {
                if recording == id {
                    Text("Press new keys").foregroundStyle(.secondary)
                        .background(KeyCatcher { event in
                            recording = nil
                            // Escape leaves it as it was. Delete leaves it with none.
                            guard event.keyCode != 53 else { return }
                            if event.keyCode == 51, event.modifierFlags.isDisjoint(with: Shortcuts.Keys.used) { return set(nil) }
                            take(event, for: id, set)
                        })
                } else {
                    KeysText(keys: keys.isEmpty ? "None" : keys)
                }
            }
            .help("Press to change. Delete leaves it without any.")
            .accessibilityLabel("Change the shortcut for \(title)")
        }
    }

    private func take(_ event: NSEvent, for id: String, _ set: (Shortcuts.Keys?) -> Void) {
        guard let keys = Shortcuts.Keys(event) else { return }
        // Anywhere on the Mac, any modifier but Shift will do.
        let isAllowed = id == "drop" ? !keys.flags.isDisjoint(with: [.command, .option, .control]) : keys.isAllowed
        guard isAllowed else {
            problem = id == "drop" ? "Hold ⌘, ⌥ or ⌃ with another key." : "Hold ⌘, or ⌃ with ⌥ or ⇧, so the programs in your panes keep their own keys."
            return
        }
        let item = groups.flatMap(\.shortcuts).first { $0.id == id }?.item
        if let owner = Shortcuts.owner(of: keys, besides: item) {
            problem = "\(keys.text) is already \(owner)."
            return
        }
        set(keys)
    }
}

private struct KeysText: View {
    let keys: String
    var body: some View {
        Text(keys).font(.system(size: 13).monospacedDigit()).kerning(keys == "None" ? 0 : 1.5)
    }
}

/// The next key pressed, before the menus see it.
private struct KeyCatcher: NSViewRepresentable {
    let onKey: (NSEvent) -> Void

    final class Watch {
        var monitor: Any?
        deinit { monitor.map(NSEvent.removeMonitor) }
    }

    func makeCoordinator() -> Watch { Watch() }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            onKey(event)
            return nil
        }
        return NSView()
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// Shortcuts as the menus have them, so this list can't disagree with them.
@MainActor
private struct ShortcutGroup: Identifiable {
    struct Shortcut: Identifiable {
        let id: String
        let title: String
        let keys: String
        /// Set when you can change it.
        var item: NSMenuItem?
    }

    let id: Int
    let title: String
    let shortcuts: [Shortcut]

    static func all() -> [ShortcutGroup] {
        (NSApp.mainMenu?.items ?? []).enumerated().compactMap { index, menu in
            // Some items are macOS's own additions to the Edit menu.
            let items = (menu.submenu?.items ?? []).filter {
                Shortcuts.canChange($0) || (!$0.keyEquivalent.isEmpty && !$0.isHidden && $0.keyEquivalentModifierMask.contains(.command)
                    && $0.action != #selector(AppDelegate.goToSession(_:)))
            }
            guard !items.isEmpty else { return nil }
            var shortcuts = items.enumerated().map {
                Shortcut(
                    id: "\(index).\($0.offset)",
                    title: $0.element.title.trimmingCharacters(in: CharacterSet(charactersIn: "…")),
                    keys: $0.element.shortcutText,
                    item: Shortcuts.canChange($0.element) ? $0.element : nil
                )
            }
            if menu.submenu === NSApp.windowsMenu {
                shortcuts.append(Shortcut(id: "sessions", title: "Go to Session 1 to 9", keys: "⌘1–9"))
            }
            return ShortcutGroup(id: index, title: menu.submenu?.title ?? "", shortcuts: shortcuts)
        }
    }
}

extension NSMenuItem {
    /// Its shortcut as the menu shows it, such as ⇧⌘T.
    var shortcutText: String { Shortcuts.Keys.text(key: keyEquivalent, flags: keyEquivalentModifierMask) }
}

extension Shortcuts.Keys {
    var text: String { Self.text(key: key, flags: flags) }

    static func text(key: String, flags: NSEvent.ModifierFlags) -> String {
        guard !key.isEmpty else { return "" }
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        // A capital letter asks for Shift by itself.
        if flags.contains(.shift) || key != key.lowercased() { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        let code = key.unicodeScalars.first.map { Int($0.value) } ?? 0
        if (NSF1FunctionKey...NSF20FunctionKey).contains(code) { return text + "F\(code - NSF1FunctionKey + 1)" }
        return text + (named[code] ?? key.uppercased())
    }

    private static let named = [
        13: "↩", 3: "⌤", 9: "⇥", 25: "⇥", 27: "⎋", 32: "Space", 127: "⌫", 8: "⌫",
        NSLeftArrowFunctionKey: "←", NSRightArrowFunctionKey: "→", NSUpArrowFunctionKey: "↑", NSDownArrowFunctionKey: "↓",
        NSHomeFunctionKey: "↖", NSEndFunctionKey: "↘", NSPageUpFunctionKey: "⇞", NSPageDownFunctionKey: "⇟", NSDeleteFunctionKey: "⌦",
    ]
}
