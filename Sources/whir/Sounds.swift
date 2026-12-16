import AppKit

/// The moments worth a sound.
enum AgentEvent: String, CaseIterable, Identifiable {
    case blocked, done, error

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blocked: return "Needs you"
        case .done: return "Finished"
        case .error: return "Failed"
        }
    }

    init?(_ state: AgentState) {
        switch state {
        case .blocked: self = .blocked
        case .done: self = .done
        case .error: self = .error
        case .idle, .working: return nil
        }
    }
}

/// What to play for an event: nothing, one of the Mac's own sounds by name, or
/// a file of yours.
enum SoundChoice: Hashable, RawRepresentable {
    case none
    case system(String)
    case file(String)

    init?(rawValue: String) {
        if rawValue == "none" { self = .none }
        else if rawValue.hasPrefix("system:") { self = .system(String(rawValue.dropFirst(7))) }
        else if rawValue.hasPrefix("file:") { self = .file(String(rawValue.dropFirst(5))) }
        else { return nil }
    }

    var rawValue: String {
        switch self {
        case .none: return "none"
        case let .system(name): return "system:\(name)"
        case let .file(name): return "file:\(name)"
        }
    }

    static func `default`(for event: AgentEvent) -> SoundChoice {
        switch event {
        case .blocked: return .system("Glass")
        case .done: return .system("Purr")
        case .error: return .system("Basso")
        }
    }
}

/// Sound preferences and playback.
final class Sounds: ObservableObject {
    static let shared = Sounds()

    @Published private(set) var choices: [AgentEvent: SoundChoice]
    @Published var volume: Double {
        didSet { UserDefaults.standard.set(volume, forKey: "whir.sound.volume") }
    }

    /// Kept while playing: NSSound stops when it is released.
    private var playing: NSSound?

    private init() {
        let defaults = UserDefaults.standard
        choices = Dictionary(uniqueKeysWithValues: AgentEvent.allCases.map { event in
            let saved = defaults.string(forKey: Self.key(event)).flatMap(SoundChoice.init(rawValue:))
            return (event, saved ?? .default(for: event))
        })
        volume = defaults.object(forKey: "whir.sound.volume") as? Double ?? 0.7
    }

    private static func key(_ event: AgentEvent) -> String { "whir.sound.\(event.rawValue)" }

    func choice(for event: AgentEvent) -> SoundChoice { choices[event] ?? .none }

    func set(_ choice: SoundChoice, for event: AgentEvent) {
        choices[event] = choice
        UserDefaults.standard.set(choice.rawValue, forKey: Self.key(event))
    }

    func play(_ event: AgentEvent) {
        guard let sound = Self.load(choice(for: event)) else { return }
        playing?.stop()
        sound.volume = Float(volume)
        sound.play()
        playing = sound
    }

    private static func load(_ choice: SoundChoice) -> NSSound? {
        switch choice {
        case .none: return nil
        // A copy: the named sound is shared, and its volume would be too.
        case let .system(name): return NSSound(named: name)?.copy() as? NSSound
        case let .file(name):
            return NSSound(contentsOf: directory.appendingPathComponent(name), byReference: true)
        }
    }

    // MARK: - Available sounds

    static let system: [String] = {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Sounds")) ?? []
        return files.map { ($0 as NSString).deletingPathExtension }.sorted()
    }()

    private static var directory: URL { Control.directory.appendingPathComponent("sounds", isDirectory: true) }

    /// Take a copy of a sound file, so moving or deleting the original later
    /// does not silence the event. Returns nil if it can't be played.
    func importFile(_ source: URL) throws -> SoundChoice? {
        guard NSSound(contentsOf: source, byReference: true) != nil else { return nil }
        let manager = FileManager.default
        try manager.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let target = Self.directory.appendingPathComponent(source.lastPathComponent)
        if source.standardizedFileURL != target.standardizedFileURL {
            if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
            try manager.copyItem(at: source, to: target)
        }
        return .file(target.lastPathComponent)
    }
}
