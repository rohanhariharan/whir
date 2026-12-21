import Darwin
import Foundation

/// Every terminal's shell lives in a small process of its own, a keeper, which
/// is this same program started another way. The window talks to it through a
/// socket, so a shell outlasts the window when you want it to, and one that goes
/// wrong takes nothing else with it.
enum Keeping {
    /// `whir __keep <socket>`: started by the app, never by hand.
    static let argument = "__keep"
    /// Where a keeper finds the socket the app has already opened for it.
    static let listener: Int32 = 3
    /// How a screen is written down. Raise it when the terminal library changes:
    /// its format makes no promises between versions, and a keeper started by an
    /// older Whir then sends plain escape sequences instead.
    static let screenFormat = 1

    /// Whether terminals can outlive this copy of the app. A second copy running
    /// beside the first must not take its terminals, and tests leave nothing.
    static let isOn: Bool = {
        let environment = ProcessInfo.processInfo.environment
        if environment["WHIR_BACKGROUND"] != nil, environment["WHIR_KEEP"] == nil { return false }
        return Control.serverPath != Control.fallbackPath
    }()

    private static func beside(_ name: String) -> URL {
        URL(fileURLWithPath: Control.serverPath).deletingPathExtension().appendingPathExtension(name)
    }

    static var folder: URL { beside("shells") }
    static var layout: URL { beside("layout.json") }
    static func path(of shell: String) -> String { folder.appendingPathComponent(shell).path }

    /// The shells still running from before, and those that were cut off. A
    /// keeper takes its socket with it when its shell ends; one stopped from
    /// outside, as a restart stops everything, leaves it behind. Those are
    /// cleared away as they are found.
    static func lookAround() -> (running: [String], cut: [String]) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var running: [String] = [], cut: [String] = []
        for name in names.sorted() where isName(name) {
            // Saying nothing on a connection is how to ask if anyone is there.
            if let fd = Control.connect(to: path(of: name)) {
                close(fd)
                running.append(name)
            } else if errno == ECONNREFUSED {
                unlink(path(of: name))
                cut.append(name)
            }
        }
        return (running, cut)
    }

    /// Names end up in paths, and the layout they are read from is only a file.
    static func isName(_ name: String) -> Bool { name.wholeMatch(of: #/[0-9a-f]{12}/#) != nil }

    static func newName() -> String {
        String((0..<12).map { _ in "0123456789abcdef".randomElement()! })
    }
}

/// What the app and a keeper say to each other: a kind, a length, and that many
/// bytes. Only ever add kinds, since either side may be older than the other.
enum FrameKind: UInt8 {
    // From the app.
    case hello = 1, input, resize, end, seen, plain, clear
    // From the keeper.
    case state = 32, screen, text, output, exited, resume, begun
}

struct Hello: Codable {
    var cols: Int
    var rows: Int
    var cellWidth: Int
    var cellHeight: Int
    /// Go on without a window if this one disappears.
    var keeps: Bool
    var screenFormat: Int
    /// For a shell that hasn't started yet.
    var shell: String?
    /// What to give it, if it isn't a login shell.
    var arguments: [String]?
    /// What it runs is on another computer, and may be tmux.
    var isLinked: Bool?
    var folders: [String]?
    /// Where to write down what it prints.
    var log: String?
    /// The shell marks where each command starts and ends.
    var marksCommands: Bool?
}

struct Resize: Codable {
    var cols: Int
    var rows: Int
    var cellWidth: Int
    var cellHeight: Int
}

struct KeeperState: Codable {
    var pid: Int32
    var shellName: String
    /// The shell started just now, so there is no screen to bring back.
    var isFresh: Bool
    var title: String?
    var exitCode: Int32?
    /// When the last command ended, in seconds since 1970.
    var commandEnded: Double?
    var records: AgentRecords
    /// How programs in here want to be started again.
    var resumes: [Resume]?
    /// Where the commands on its screen are.
    var commands: [CommandMark.Saved]?
    /// The shell is showing a prompt, waiting for a command.
    var isAtPrompt: Bool?
    /// Where the shell last said it was.
    var folder: String?
    /// Where a shell on another computer is.
    var place: TmuxLink.Place?
}

struct ShellExit: Codable {
    var status: Int32
    var uptime: Double
}

enum Frame {
    static let headerSize = 5
    /// Far past any real screen. Longer means the other side makes no sense.
    static let limit = 512 * 1024 * 1024

    static func make<Bytes: Collection>(_ kind: FrameKind, _ payload: Bytes) -> [UInt8] where Bytes.Element == UInt8 {
        var bytes: [UInt8] = [kind.rawValue]
        bytes.reserveCapacity(headerSize + payload.count)
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: payload)
        return bytes
    }

    static func make(_ kind: FrameKind) -> [UInt8] { make(kind, [UInt8]()) }

    static func make<Value: Encodable>(_ kind: FrameKind, json value: Value) -> [UInt8] {
        make(kind, (try? JSONEncoder().encode(value)) ?? Data())
    }
}

/// Puts frames back together from however the bytes arrive.
struct FrameReader {
    private var buffer: [UInt8] = []
    private var start = 0
    private(set) var isBroken = false

    mutating func append(_ bytes: ArraySlice<UInt8>) {
        if start > 0, start == buffer.count || start > 1 << 20 {
            buffer.removeFirst(start)
            start = 0
        }
        buffer.append(contentsOf: bytes)
    }

    /// The next whole frame. Its kind is nil if this version doesn't know it.
    mutating func next() -> (kind: FrameKind?, payload: ArraySlice<UInt8>)? {
        guard !isBroken, buffer.count - start >= Frame.headerSize else { return nil }
        let length = buffer[(start + 1)..<(start + 5)].reduce(0) { $0 << 8 | Int($1) }
        guard length <= Frame.limit else { isBroken = true; return nil }
        let body = start + Frame.headerSize
        guard buffer.count - body >= length else { return nil }
        let kind = FrameKind(rawValue: buffer[start])
        start = body + length
        return (kind, buffer[body..<(body + length)])
    }
}
