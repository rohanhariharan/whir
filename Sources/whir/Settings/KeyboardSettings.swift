import AppKit
import SwiftUI

struct KeyboardSettings: View {
    @State private var optionIsMeta = Preferences.optionIsMeta
    private let groups = ShortcutGroup.all()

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
            ForEach(groups) { group in
                Section(group.title) {
                    ForEach(group.shortcuts) { shortcut in
                        LabeledContent(shortcut.title) {
                            Text(shortcut.keys)
                                .font(.system(size: 13).monospacedDigit())
                                .kerning(1.5)
                        }
                    }
                }
            }
        }
    }
}

/// Shortcuts as the menus have them, so this list can't disagree with them.
private struct ShortcutGroup: Identifiable {
    struct Shortcut: Identifiable {
        let id: Int
        let title: String
        let keys: String
    }

    let id: Int
    let title: String
    let shortcuts: [Shortcut]

    static func all() -> [ShortcutGroup] {
        (NSApp.mainMenu?.items ?? []).enumerated().compactMap { index, menu in
            // Some items are macOS's own additions to the Edit menu.
            let items = (menu.submenu?.items ?? []).filter {
                !$0.keyEquivalent.isEmpty && !$0.isHidden && $0.keyEquivalentModifierMask.contains(.command)
            }
            guard !items.isEmpty else { return nil }
            return ShortcutGroup(id: index, title: menu.submenu?.title ?? "", shortcuts: items.enumerated().map {
                Shortcut(
                    id: $0.offset,
                    title: $0.element.title.trimmingCharacters(in: CharacterSet(charactersIn: "…")),
                    keys: keys($0.element)
                )
            })
        }
    }

    private static func keys(_ item: NSMenuItem) -> String { item.shortcutText }
}

extension NSMenuItem {
    /// Its shortcut as the menu shows it, such as ⇧⌘T.
    var shortcutText: String {
        let key = keyEquivalent
        guard !key.isEmpty else { return "" }
        let flags = keyEquivalentModifierMask
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        // A capital letter asks for Shift by itself.
        if flags.contains(.shift) || key != key.lowercased() { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        return text + (Self.arrows[key.unicodeScalars.first.map { Int($0.value) } ?? 0] ?? key.uppercased())
    }

    private static let arrows = [
        13: "↩", NSLeftArrowFunctionKey: "←", NSRightArrowFunctionKey: "→", NSUpArrowFunctionKey: "↑", NSDownArrowFunctionKey: "↓",
    ]
}
