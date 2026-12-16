import Foundation

/// What an agent wants you to know at a glance, most urgent last.
enum AgentState: Int, Comparable, Codable {
    case idle, done, working, error, blocked

    static func < (a: AgentState, b: AgentState) -> Bool { a.rawValue < b.rawValue }

    /// States that stay put until someone has looked.
    var waitsToBeSeen: Bool { self == .done || self == .error }
}

struct AgentActivity: Equatable, Codable {
    var state: AgentState
    /// One line from the program: what it is asking, doing or has done. This is
    /// untrusted text, already cleaned for display.
    var message: String
}

/// One program status report (OSC 7501), copied out of libghostty.
struct AgentReport {
    var id: String
    /// nil means clear: forget this record and everything beneath it.
    var state: AgentState?
    var message: String
    var title: String
}

/// The status records of one terminal, kept the way the protocol asks:
/// https://www.superlogical.com/rex/docs/build/program-status
struct AgentRecords: Codable {
    private struct Record: Codable {
        var activity: AgentActivity
        var order: Int
    }

    private static let limit = 256
    private var records: [String: Record] = [:]
    private var counter = 0
    /// The program running now speaks the protocol, so silence means it has
    /// nothing going on rather than that we can't tell.
    private(set) var isReporting = false

    /// The one thing to show for this terminal: its most urgent record, and the
    /// most recent of those if several tie.
    var summary: AgentActivity? {
        records.values
            .filter { $0.activity.state != .idle }
            .max { ($0.activity.state, $0.order) < ($1.activity.state, $1.order) }?
            .activity
    }

    mutating func apply(_ report: AgentReport) {
        isReporting = true
        guard let state = report.state else {
            if report.id.isEmpty { records.removeAll() }
            records = records.filter { $0.key != report.id && !$0.key.hasPrefix(report.id + "/") }
            return
        }
        // Agents differ in how they say a turn is over. Some report done; others,
        // OpenCode among them, go straight from working to idle. Either way
        // there is a result to look at, and it stays until someone has.
        if report.id.isEmpty, state == .idle, let previous = records[""]?.activity {
            if previous.state.waitsToBeSeen { return }
            if previous.state == .working {
                counter += 1
                records[""] = Record(activity: AgentActivity(state: .done, message: ""), order: counter)
                return
            }
        }
        counter += 1
        let text = report.message.isEmpty ? report.title : report.message
        records[report.id] = Record(
            activity: AgentActivity(state: state, message: Self.clean(text)), order: counter
        )
        if records.count > Self.limit, let oldest = records.min(by: { $0.value.order < $1.value.order }) {
            records.removeValue(forKey: oldest.key)
        }
    }

    /// The program is gone, so it is neither working nor waiting. What it
    /// finished or failed at still stands.
    ///
    /// If the program spoke for itself, its own record is the result: a subtask
    /// that finished an hour ago is not news because the program has now quit.
    mutating func programEnded() {
        isReporting = false
        let hasRoot = records[""] != nil
        records = records.filter {
            $0.value.activity.state.waitsToBeSeen && (!hasRoot || $0.key.isEmpty)
        }
    }

    mutating func markSeen() {
        records = records.filter { !$0.value.activity.state.waitsToBeSeen }
    }

    /// Drop anything that could reorder or hide text once it is outside the
    /// terminal, such as direction overrides.
    private static func clean(_ text: String) -> String {
        let visible = text.unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse: return false
            default: return true
            }
        }
        return String(String(String.UnicodeScalarView(visible)).prefix(200))
            .trimmingCharacters(in: .whitespaces)
    }
}
