import AppKit
import UserNotifications

/// Notifications from macOS, for when Whir isn't what you are looking at. Each
/// pane has at most one: the next takes its place, and looking clears it.
final class Notifier: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    struct Note: Equatable {
        var pane: String
        var title: String
        var body: String
    }

    static let shared = Notifier()
    private static let key = "whir.notifications"
    private static let commandsKey = "whir.notifications.commands"

    @Published var isOn = UserDefaults.standard.object(forKey: key) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(isOn, forKey: Self.key)
            if isOn { askPermission() } else { center?.removeAllDeliveredNotifications() }
        }
    }
    /// Also when a command that ran for a while ends.
    @Published var tellsOfCommands = UserDefaults.standard.object(forKey: commandsKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(tellsOfCommands, forKey: Self.commandsKey) }
    }
    /// macOS has been told not to show any from Whir.
    @Published private(set) var isBlocked = false

    /// One was pressed: the pane it came from.
    var onOpen: ((String) -> Void)?
    /// Takes the place of macOS, for tests.
    var deliver: ((Note) -> Void)?

    /// Only a real app has one; asking from a bare program ends it.
    private lazy var center: UNUserNotificationCenter? = Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    private var showing = Set<String>()

    /// Before launching ends, or the press that opened Whir is lost.
    func start() {
        center?.delegate = self
        refresh()
    }

    func refresh() {
        center?.getNotificationSettings { settings in
            DispatchQueue.main.async { self.isBlocked = settings.authorizationStatus == .denied }
        }
    }

    private func askPermission(then: @escaping () -> Void = {}) {
        center?.requestAuthorization(options: [.alert]) { allowed, _ in
            DispatchQueue.main.async {
                self.refresh()
                if allowed { then() }
            }
        }
    }

    func post(_ note: Note) {
        guard isOn else { return }
        showing.insert(note.pane)
        if let deliver { return deliver(note) }
        // macOS asks the first time there is something to show, and answers
        // for itself after that.
        askPermission { [weak self] in
            // Seen while it was asking.
            guard let self, self.showing.contains(note.pane) else { return }
            // No sound: Whir plays its own.
            let content = UNMutableNotificationContent()
            content.title = note.title
            content.body = note.body
            self.center?.add(UNNotificationRequest(identifier: note.pane, content: content, trigger: nil))
        }
    }

    /// These panes have been looked at.
    func clear(_ panes: [String]) {
        let seen = panes.filter { showing.remove($0) != nil }
        if !seen.isEmpty { center?.removeDeliveredNotifications(withIdentifiers: seen) }
    }

    func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - From macOS

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        handler([.banner, .list])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler handler: @escaping () -> Void
    ) {
        let pane = response.notification.request.identifier
        DispatchQueue.main.async {
            self.showing.remove(pane)
            self.onOpen?(pane)
            handler()
        }
    }
}
