import SwiftUI
import UniformTypeIdentifiers

struct NotificationSettings: View {
    @ObservedObject var sounds: Sounds
    @ObservedObject private var notifier = Notifier.shared
    @Environment(\.colorScheme) private var scheme
    @State private var problem: String?

    private var theme: Theme { Theme(isDark: scheme == .dark) }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $notifier.isOn) {
                    SettingLabel(
                        title: "Show notifications",
                        detail: "When an agent needs you, finishes or fails while you’re in another app, or a program asks to show one."
                    )
                }
                if notifier.isOn {
                    Toggle(isOn: $notifier.tellsOfCommands) {
                        SettingLabel(
                            title: "Long commands",
                            detail: "When a command that ran for over \(Int(LongCommand.least)) seconds ends while you’re in another app. Needs zsh or fish."
                        )
                    }
                }
                if notifier.isOn, notifier.isBlocked {
                    LabeledContent("Turned off for Whir in System Settings") {
                        Button("Open System Settings") { notifier.openSystemSettings() }
                    }
                }
            }
            .onAppear { notifier.refresh() }
            Section {
                ForEach(AgentEvent.allCases) { event in
                    LabeledContent {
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
                    } label: {
                        Label {
                            Text(event.title)
                        } icon: {
                            // The same mark the sidebar shows.
                            Image(systemName: event.symbol)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(Color(theme.pane), Color(event.color(theme)))
                                .font(.system(size: 15, weight: .semibold))
                        }
                    }
                }
            } footer: {
                Text("You won’t hear these from the pane you’re typing in.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                LabeledContent("Volume") {
                    Slider(value: $sounds.volume, in: 0.05...1) {
                        Text("Volume")
                    } minimumValueLabel: {
                        Image(systemName: "speaker.fill")
                    } maximumValueLabel: {
                        Image(systemName: "speaker.wave.3.fill")
                    }
                    .labelsHidden()
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
                    .frame(width: 220)
                }
            }
        }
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

private extension AgentEvent {
    var symbol: String {
        switch self {
        case .blocked: return "exclamationmark.circle.fill"
        case .done: return "checkmark.circle.fill"
        case .error: return "xmark.circle.fill"
        }
    }

    func color(_ theme: Theme) -> NSColor {
        switch self {
        case .blocked: return theme.waiting
        case .done: return theme.finished
        case .error: return theme.failed
        }
    }
}
