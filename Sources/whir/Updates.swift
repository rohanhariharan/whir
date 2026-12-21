import AppKit
import Combine

/// Asks ptype.app, once a day, which version of Whir is the newest. It only
/// tells you. Getting it is up to you: from Settings if it is signed (see
/// Updater), or from a page this app already knows the address of.
@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()
    static let page = URL(string: "https://ptype.app/whir/#download")!

    /// This app's version. Nil when it was run from source, which has none.
    let version: String?
    /// The newest there is, as of the last answer.
    @Published private(set) var latest: String?
    /// The same with its signature. Asked for again each time Whir opens.
    @Published private(set) var release: Updater.Release?
    @Published private(set) var lastCheck: Date?
    @Published private(set) var isChecking = false
    /// Why the last check didn't get an answer.
    @Published private(set) var problem: String?
    @Published var isAutomatic: Bool { didSet { save() } }

    /// The newer version, if there is one.
    var available: String? {
        guard let version, let latest, Self.isNewer(latest, than: version) else { return nil }
        return latest
    }

    private let source: URL
    /// A test copy says what it is and where to ask, and remembers nothing.
    private let isTest: Bool
    private var timer: Timer?
    private static let day: TimeInterval = 24 * 60 * 60

    private static let automaticKey = "whir.updates.automatic"
    private static let latestKey = "whir.updates.latest"
    private static let lastKey = "whir.updates.last"
    /// The version this Mac last opened, so a new one can say what changed.
    private static let openedKey = "whir.updates.opened"
    /// What is new in the version being installed, kept across the restart.
    static let changesKey = "whir.updates.changes"

    private init() {
        let environment = ProcessInfo.processInfo.environment, defaults = UserDefaults.standard
        isTest = environment["WHIR_BACKGROUND"] != nil
        source = isTest ? environment["WHIR_UPDATES"].flatMap(URL.init) ?? URL(string: "http://127.0.0.1:9/")! : URL(string: "https://ptype.app/whir.json")!
        version = (isTest ? environment["WHIR_VERSION"] : nil)
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        isAutomatic = isTest ? true : defaults.object(forKey: Self.automaticKey) as? Bool ?? true
        if !isTest {
            latest = defaults.string(forKey: Self.latestKey).flatMap { Self.parts($0) == nil ? nil : $0 }
            lastCheck = defaults.object(forKey: Self.lastKey) as? Date
        }
    }

    private func save() {
        guard !isTest else { return }
        let defaults = UserDefaults.standard
        defaults.set(isAutomatic, forKey: Self.automaticKey)
        defaults.set(latest, forKey: Self.latestKey)
        defaults.set(lastCheck, forKey: Self.lastKey)
    }

    /// Check soon, then whenever a day has passed. A Mac that was asleep or
    /// offline is tried again within the hour.
    func start() {
        guard !isTest, version != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { Task { @MainActor in await Updates.shared.checkIfDue() } }
        let timer = Timer(timeInterval: 60 * 60, repeats: true) { _ in Task { @MainActor in await Updates.shared.checkIfDue() } }
        timer.tolerance = 10 * 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func checkIfDue() async {
        // Known about from last time, but not how to get it.
        if isAutomatic, available != nil, release == nil { return await check() }
        // A clock that was wrong may have left a time still to come.
        if let lastCheck, (0..<Self.day).contains(Date().timeIntervalSince(lastCheck)) { return }
        if isAutomatic { await check() }
    }

    func check() async {
        guard version != nil, !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            let answer = try await ask()
            (latest, release) = (answer.version, answer)
            lastCheck = Date()
            problem = nil
            save()
        } catch {
            problem = error is URLError ? "Couldn’t reach ptype.app." : "ptype.app gave an answer Whir doesn’t understand."
        }
    }

    private struct NotUnderstood: Error {}

    private func ask() async throws -> Updater.Release {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        var request = URLRequest(url: source, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        // Left alone, these would give away your macOS version and language.
        request.setValue("Whir", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let (bytes, response) = try await session.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw NotUnderstood() }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > 64 << 10 { throw NotUnderstood() }
        }
        guard let answer = try? JSONDecoder().decode(Updater.Release.self, from: data), Self.parts(answer.version) != nil else { throw NotUnderstood() }
        return answer
    }

    /// `0.10.2` as numbers. Nil for anything else, since this ends up on screen.
    private static func parts(_ version: String) -> [Int]? {
        guard version.wholeMatch(of: #/[0-9]{1,4}(\.[0-9]{1,4}){1,2}/#) != nil else { return nil }
        let numbers = version.split(separator: ".").compactMap { Int($0) }
        return numbers + Array(repeating: 0, count: 3 - numbers.count)
    }

    static func isNewer(_ one: String, than other: String) -> Bool {
        guard let one = parts(one), let other = parts(other) else { return false }
        return other.lexicographicallyPrecedes(one)
    }

    /// Install it if that can be done from here, or go to its page.
    func get() {
        guard let release else {
            // Known about from last time, but not yet how to get it.
            Task {
                await check()
                if release != nil { get() } else if let problem { Updater.shared.report(problem) }
            }
            return
        }
        if Updater.canInstall(release) { Updater.shared.install(release) } else { openPage() }
    }

    func openPage() { NSWorkspace.shared.open(Self.page) }

    // MARK: - What changed

    /// What is new in this version, once: the first time it opens after an
    /// older one. Nil the first time Whir opens at all.
    func changesSinceLastOpened() async -> Updater.Changes? {
        guard let version else { return nil }
        // A test copy is told what it was before, and remembers nothing.
        if isTest {
            guard let before = ProcessInfo.processInfo.environment["WHIR_OPENED"], Self.isNewer(version, than: before),
                  let answer = try? await ask(), answer.version == version else { return nil }
            return answer.signedChanges
        }
        let defaults = UserDefaults.standard
        // Versions before this one didn't keep track, but they did check.
        let before = defaults.string(forKey: Self.openedKey) ?? (lastCheck != nil ? "0.0" : nil)
        defaults.set(version, forKey: Self.openedKey)
        let kept = Updater.Changes(saved: defaults.dictionary(forKey: Self.changesKey))
        defaults.removeObject(forKey: Self.changesKey)
        guard let before, Self.isNewer(version, than: before) else { return nil }
        if let kept, kept.version == version { return kept }
        // Updated some other way: ask, unless you said not to.
        guard isAutomatic, let answer = try? await ask(), answer.version == version else { return nil }
        return answer.signedChanges
    }

    /// Show what is new in this version over the window.
    func showChanges(in window: NSWindow) {
        Task { @MainActor in
            guard let changes = await changesSinceLastOpened() else { return }
            ChangesSheet.show(changes, over: window)
        }
    }
}
