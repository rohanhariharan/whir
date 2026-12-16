import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Settings window (⌘,). Each tab is one `add` below.
final class SettingsWindow: NSWindowController {
    static let shared = SettingsWindow()

    private init() {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar

        func add<Content: View>(_ title: String, symbol: String, _ content: Content) {
            let host = NSHostingController(rootView: content)
            host.sizingOptions = .preferredContentSize
            host.title = title
            let item = NSTabViewItem(viewController: host)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            tabs.addTabViewItem(item)
        }
        add("Notifications", symbol: "bell", NotificationSettings(sounds: .shared))
        add("Keyboard", symbol: "keyboard", KeyboardSettings())
        add("Agents", symbol: "sparkles", AgentSettings())

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        guard let window else { return }
        if !window.isVisible { window.center() }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }
}

private struct AgentSettings: View {
    @State private var allowsControl = Preferences.allowsControl

    var body: some View {
        Form {
            Section {
                Toggle("Let programs control Whir", isOn: $allowsControl)
                    .onChange(of: allowsControl) { _, value in Preferences.allowsControl = value }
            } footer: {
                Text("Agents can open, read and type into any pane, and use pages you are signed in to in Whir's browser.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct KeyboardSettings: View {
    @State private var optionIsMeta = Preferences.optionIsMeta

    var body: some View {
        Form {
            Section {
                Toggle("Use Option as Meta", isOn: $optionIsMeta)
                    .onChange(of: optionIsMeta) { _, value in Preferences.optionIsMeta = value }
            } footer: {
                Text("For shortcuts such as ⌥B to move back a word. Option then stops typing accents and symbols.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct NotificationSettings: View {
    @ObservedObject var sounds: Sounds
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                ForEach(AgentEvent.allCases) { event in
                    LabeledContent(event.title) {
                        HStack(spacing: 8) {
                            picker(for: event)
                            Button { sounds.play(event) } label: {
                                Image(systemName: "play.fill").imageScale(.small)
                            }
                            .buttonStyle(.borderless)
                            .disabled(sounds.choice(for: event) == .none)
                            .help("Play")
                            .accessibilityLabel("Play the sound for \(event.title)")
                        }
                    }
                }
                LabeledContent("Volume") {
                    Slider(value: $sounds.volume, in: 0.05...1)
                        .frame(width: 180)
                        .accessibilityLabel("Volume")
                }
            } footer: {
                Text("You won’t hear these from the pane you’re typing in.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .alert("That sound can’t be used", isPresented: .constant(problem != nil)) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    /// What the menu offers: a sound, or the way to bring your own.
    private enum Option: Hashable {
        case sound(SoundChoice)
        case chooseFile
    }

    private func picker(for event: AgentEvent) -> some View {
        let current = sounds.choice(for: event)
        return Picker("Sound for \(event.title)", selection: Binding<Option>(
            get: { .sound(current) },
            set: { option in
                switch option {
                case let .sound(choice):
                    sounds.set(choice, for: event)
                    sounds.play(event)
                case .chooseFile:
                    // Let the menu close before a modal panel takes over.
                    DispatchQueue.main.async { chooseFile(for: event) }
                }
            }
        )) {
            Text("None").tag(Option.sound(.none))
            Divider()
            if case .file = current { Text(Self.name(current)).tag(Option.sound(current)) }
            ForEach(Sounds.system, id: \.self) { Text($0).tag(Option.sound(.system($0))) }
            Divider()
            Text("Choose File…").tag(Option.chooseFile)
        }
        .labelsHidden()
        .fixedSize()
    }

    private static func name(_ choice: SoundChoice) -> String {
        switch choice {
        case .none: return "None"
        case let .system(name): return name
        case let .file(name): return (name as NSString).deletingPathExtension
        }
    }

    private func chooseFile(for event: AgentEvent) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let choice = try sounds.importFile(url) else {
                problem = "macOS can’t play “\(url.lastPathComponent)”. Try an AIFF, WAV, MP3 or M4A file."
                return
            }
            sounds.set(choice, for: event)
            sounds.play(event)
        } catch {
            problem = error.localizedDescription
        }
    }
}
