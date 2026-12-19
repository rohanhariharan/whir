import CryptoKit
import Darwin
import Foundation

/// How a program wants to be started again, as it said itself with OSC 7577:
/// https://www.superlogical.com/rex/docs/build/program-resume
struct Resume: Codable, Equatable {
    /// The program, and what it is given, each word by itself.
    var words: [String]
    var folder: String
    /// The program it belongs to, and when that started, to know it again.
    var owner: Int32
    var began: Double
    var time: Double

    var isRunning: Bool { Processes.started(owner).map { abs($0.timeIntervalSince1970 - began) < 1 } ?? false }

    // MARK: - Starting it

    private static func file(_ name: String, beside socket: String) -> URL {
        URL(fileURLWithPath: socket).deletingLastPathComponent().appendingPathComponent("resume-\(name).json")
    }

    /// What to type in a new shell. The words wait in a file, so none of them
    /// is ever read as something for the shell to do.
    var command: String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        let name = Keeping.newName()
        let path = Self.file(name, beside: Control.serverPath).path
        guard FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600]) else { return nil }
        return "whir resume \(name)"
    }

    /// `whir resume <name>`: become that program. Returns only if it can't.
    static func run(_ name: String) -> String {
        guard Keeping.isName(name) else { return "whir resume is for Whir's own use" }
        let file = file(name, beside: Control.socketPath)
        guard let data = try? Data(contentsOf: file), let resume = try? JSONDecoder().decode(Resume.self, from: data) else {
            return "that has been opened already"
        }
        unlink(file.path)
        guard chdir(resume.folder) == 0 else { return "\(resume.folder) is gone" }
        var arguments = resume.words.map { strdup($0) } + [nil]
        execvp(arguments[0], &arguments)
        return "\(resume.words[0]): \(String(cString: strerror(errno)))"
    }
}

/// What programs in one terminal have reported. Only those that know its token,
/// which is in the environment of what it runs, are believed: text that merely
/// ends up on the screen can't ask for anything to be run.
struct ResumeReports {
    static let variable = "OSC7577_TOKEN"
    static let window = 60.0

    static func newToken() -> String {
        Data((0..<24).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    let token: String
    private(set) var records: [Int32: Resume] = [:]
    private var times: [Int32: Double] = [:]

    init(token: String) { self.token = token }

    /// Read what came after `7577;`. True if that changed anything.
    mutating func read(_ body: String, shell: pid_t, now: Double = Date().timeIntervalSince1970) -> Bool {
        guard let end = body.range(of: ":mac=", options: .backwards) else { return false }
        let signed = String(body[..<end.lowerBound]), mac = String(body[end.upperBound...])
        let expected = SHA256.hash(data: Data("\(signed):\(token)".utf8)).map { String(format: "%02x", $0) }.joined()
        guard mac.utf8.count == 64, zip(mac.utf8, expected.utf8).reduce(0, { $0 | ($1.0 ^ $1.1) }) == 0 else { return false }

        var pairs: [String: String] = [:], isBroken = false
        for pair in signed.split(separator: ":", omittingEmptySubsequences: false) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, parts[0].wholeMatch(of: #/[a-z]+/#) != nil, parts[0] != "mac",
                  parts[1].wholeMatch(of: #/[A-Za-z0-9_.,+\/=-]*/#) != nil, pairs[parts[0]] == nil
            else { isBroken = true; continue }
            pairs[parts[0]] = parts[1]
        }
        guard let time = pairs["time"].flatMap(Self.number), abs(Double(time) - now) <= Self.window,
              let owner = pairs["pid"].flatMap(Self.number).flatMap(Int32.init(exactly:)), Double(time) >= times[owner] ?? 0
        else { return false }
        times[owner] = Double(time)
        // Ones that have ended make room.
        records = records.filter { $0.value.isRunning || $0.key == owner }
        let before = records[owner]
        // One that makes no sense still takes back the last.
        records[owner] = isBroken ? nil : Self.record(pairs, owner: owner, time: Double(time), shell: shell)
        return records[owner] != before
    }

    private static func number(_ text: String) -> Int? { text.wholeMatch(of: #/[1-9][0-9]*/#) == nil ? nil : Int(text) }

    private static func record(_ pairs: [String: String], owner: Int32, time: Double, shell: pid_t) -> Resume? {
        guard pairs["clear"] == nil, pairs["need"].map({ $0.split(separator: ",").allSatisfy { ["pid", "time", "mac", "argv", "cwd", "clear", "need"].contains($0) } }) ?? true,
              let list = pairs["argv"], Processes.shareTerminal(owner, shell), let began = Processes.started(owner)
        else { return nil }
        let words = list.split(separator: ",", omittingEmptySubsequences: false).map { text(String($0)) }
        guard (1...64).contains(words.count), let first = words[0], !first.isEmpty, !words.contains(nil),
              first.hasPrefix("/") || (!first.hasPrefix("-") && !first.contains("/") && !first.contains("\\"))
        else { return nil }
        var folder = Processes.folder(of: owner)
        if let given = pairs["cwd"] {
            guard let path = text(given), path.hasPrefix("/") else { return nil }
            folder = path
        }
        guard let folder else { return nil }
        return Resume(words: words.compactMap { $0 }, folder: folder, owner: owner, began: began.timeIntervalSince1970, time: time)
    }

    private static func text(_ encoded: String) -> String? {
        let short = encoded.count % 4
        // Leaving off the = signs is allowed.
        let whole = short == 0 || encoded.contains("=") ? encoded : encoded + String(repeating: "=", count: 4 - short)
        guard let data = Data(base64Encoded: whole), let text = String(data: data, encoding: .utf8),
              !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        return text
    }
}
