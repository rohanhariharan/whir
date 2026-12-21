import AppKit
import SwiftUI

/// The Settings window (⌘,): pages down the side, the chosen one beside them.
final class SettingsWindow: NSWindowController {
    static let shared = SettingsWindow()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: 614),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SettingsView())
        window.contentMinSize = NSSize(width: 740, height: 420)
        window.contentMaxSize = NSSize(width: 740, height: 1000)
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(page: SettingsPage? = nil) {
        guard let window else { return }
        if let page { UserDefaults.standard.set(page.rawValue, forKey: SettingsPage.key) }
        if !window.isVisible { window.center() }
        guard ProcessInfo.processInfo.environment["WHIR_BACKGROUND"] == nil else { return window.orderBack(nil) }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }

    /// For checking how it looks without bringing it to the front.
    func capture(to path: String) throws -> String {
        guard let view = window?.contentView?.superview,
              let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return "no picture" }
        view.cacheDisplay(in: view.bounds, to: picture)
        try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        return path
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    static let key = "whir.settings.page"
    case appearance = "Appearance", behavior = "Behavior", notifications = "Notifications", keyboard = "Keyboard", agents = "Agents", boxes = "Boxes"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .appearance: return "circle.lefthalf.filled"
        case .behavior: return "slider.horizontal.3"
        case .notifications: return "bell.fill"
        case .keyboard: return "keyboard.fill"
        case .agents: return "sparkles"
        case .boxes: return "cube.fill"
        }
    }

    var color: UInt32 {
        switch self {
        case .appearance: return 0x3f72c4
        case .behavior: return 0x3f8f6b
        case .notifications: return 0xd4643f
        case .keyboard: return 0x6b6e76
        case .agents: return 0x8a5cc0
        case .boxes: return 0x2f8a9c
        }
    }
}

struct SettingsView: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage(SettingsPage.key) private var page = SettingsPage.appearance

    private var theme: Theme { Theme(isDark: scheme == .dark) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 2) {
                ForEach(SettingsPage.allCases) { item in
                    PageRow(page: item, isSelected: item == page, theme: theme) { page = item }
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.top, 22)
            .focusable()
            .focusEffectDisabled()
            .onMoveCommand { direction in
                switch direction {
                case .up: move(-1)
                case .down: move(1)
                default: break
                }
            }
            .frame(width: 204)
            .background { Color(theme.chrome).ignoresSafeArea() }

            VStack(alignment: .leading, spacing: 0) {
                Text(page.rawValue)
                    .font(.system(size: 20, weight: .semibold))
                    .padding(.leading, 22)
                    .accessibilityAddTraits(.isHeader)
                Group {
                    switch page {
                    case .appearance: AppearanceSettings()
                    case .behavior: BehaviorSettings()
                    case .notifications: NotificationSettings(sounds: .shared)
                    case .keyboard: KeyboardSettings()
                    case .agents: AgentSettings()
                    case .boxes: BoxSettings()
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background { Color(theme.pane).ignoresSafeArea() }
        }
        .tint(Color(theme.cursor))
    }

    private func move(_ step: Int) {
        let pages = SettingsPage.allCases
        let next = (pages.firstIndex(of: page) ?? 0) + step
        if pages.indices.contains(next) { page = pages[next] }
    }
}

private struct PageRow: View {
    let page: SettingsPage
    let isSelected: Bool
    let theme: Theme
    let choose: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 9) {
                Image(systemName: page.symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Color(Palette.hex(page.color)).gradient, in: .rect(cornerRadius: 6))
                Text(page.rawValue)
                    .foregroundStyle(Color(isSelected ? theme.ink : theme.secondary))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: 34)
            .background(
                Color(isSelected ? theme.selected : isHovered ? theme.hover : .clear), in: .rect(cornerRadius: 8)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A row's name, with what it does underneath.
struct SettingLabel: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
