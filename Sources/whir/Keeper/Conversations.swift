import Foundation
import SQLite3

/// A coding agent's conversation, written down while the agent runs, so that
/// after the Mac restarts its pane can open it again where it was.
///
/// Programs can report this themselves (OSC 7577), but none of the agents Whir
/// knows do yet, so it is read from where each one keeps its own.
struct Conversation: Codable, Equatable {
    var agent: String
    var id: String
    /// Where it ran. Agents file conversations by folder, so it opens there.
    var folder: String

    static let agents = ["claude", "opencode"]

    /// What to type to open it again, or nil if anything about it is off. The
    /// id is checked, since it is typed into a shell and read from others' files.
    var command: String? {
        switch agent {
        case "claude" where id.wholeMatch(of: #/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/#) != nil:
            return "claude --resume \(id)"
        case "opencode" where id.wholeMatch(of: #/ses_[A-Za-z0-9]{8,64}/#) != nil:
            return "opencode --session \(id)"
        default:
            return nil
        }
    }

    /// The conversation open in the program `pid`, an agent called `name`.
    /// `taken` holds those other panes have, so two agents in one folder that
    /// can only be told apart by time don't both claim the same one.
    static func of(_ pid: pid_t, named name: String, taken: Set<String>) -> Conversation? {
        guard let started = Processes.started(pid) else { return nil }
        switch name {
        case "claude": return claude(pid, started: started)
        case "opencode": return opencode(pid, started: started, taken: taken)
        default: return nil
        }
    }

    // MARK: - Claude Code

    /// Claude Code keeps a note for each of its processes, named by its number,
    /// that says which conversation it has open now.
    private static func claude(_ pid: pid_t, started: Date) -> Conversation? {
        struct Note: Decodable {
            var pid: Int32
            var sessionId: String
            var cwd: String
            var startedAt: Double?
            var kind: String?
        }
        let home = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] ?? NSHomeDirectory() + "/.claude"
        guard let data = FileManager.default.contents(atPath: "\(home)/sessions/\(pid).json"),
              let note = try? JSONDecoder().decode(Note.self, from: data),
              note.pid == pid, note.kind == nil || note.kind == "interactive"
        else { return nil }
        // A note left by an earlier process that had the same number.
        if let at = note.startedAt, abs(at / 1000 - started.timeIntervalSince1970) > 60 { return nil }
        return Conversation(agent: "claude", id: note.sessionId, folder: note.cwd).checked
    }

    // MARK: - OpenCode

    /// OpenCode keeps conversations in a database, by folder. The one this
    /// process has open is the latest it wrote to since it started.
    private static func opencode(_ pid: pid_t, started: Date, taken: Set<String>) -> Conversation? {
        guard let folder = Processes.folder(of: pid) else { return nil }
        let data = ProcessInfo.processInfo.environment["XDG_DATA_HOME"] ?? NSHomeDirectory() + "/.local/share"
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2("\(data)/opencode/opencode.db", &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 200)
        let query = """
            SELECT id FROM session_v2 WHERE directory = ? AND parent_id IS NULL AND time_archived IS NULL \
            AND time_updated >= ? ORDER BY time_updated DESC LIMIT 20
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, folder, -1, transient)
        sqlite3_bind_int64(statement, 2, Int64(started.timeIntervalSince1970 * 1000))
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let text = sqlite3_column_text(statement, 0) else { continue }
            let id = String(cString: text)
            if !taken.contains(id) { return Conversation(agent: "opencode", id: id, folder: folder).checked }
        }
        return nil
    }

    private var checked: Conversation? { command != nil && folder.hasPrefix("/") ? self : nil }
}
