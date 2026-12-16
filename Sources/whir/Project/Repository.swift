import Foundation

/// A git project, only ever looked at. Everything comes back ready for the page
/// to draw: see Resources/project.js.
struct Repository {
    let root: String
    /// Where to watch. The records of a linked worktree are kept elsewhere.
    let watched: [String]
    private let git: Tool

    static func find(in folder: String) async throws -> Repository {
        guard let git = Tool.git else {
            throw CommandError("git isn't installed. Run `xcode-select --install` to get it.")
        }
        let found = await git.run(["rev-parse", "--show-toplevel"], in: folder)
        guard found.status == 0, !found.text.isEmpty else {
            throw CommandError(
                found.error.contains("not a git repository") || found.error.contains("must be run in a work tree")
                    ? "\((folder as NSString).abbreviatingWithTildeInPath) isn't in a git project." : found.error
            )
        }
        var root = found.text
        if root.hasSuffix("\n") { root.removeLast() }
        let records = await git.run(["rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir"], in: root)
        let others = Set(records.text.split(separator: "\n").map(String.init)).filter { !$0.hasPrefix(root + "/") }
        return Repository(root: root, watched: [root] + others, git: git)
    }

    /// `fsmonitor` can name a program to run, and a project brings its own
    /// settings, so it is left out.
    private static let settings = [
        "-c", "core.fsmonitor=false", "-c", "core.quotepath=false", "-c", "diff.noprefix=false",
        "-c", "diff.mnemonicPrefix=false", "--no-pager",
    ]
    private static let patch = [
        "--no-color", "--no-ext-diff", "--no-textconv", "--find-renames", "--unified=3", "--src-prefix=a/", "--dst-prefix=b/",
    ]

    private func run(_ arguments: [String], limit: Int = 12 << 20) async throws -> Tool.Output {
        let output = await git.run(Self.settings + arguments, in: root, limit: limit)
        guard output.status == 0 || output.isCut else {
            throw CommandError(output.error.isEmpty ? "git \(arguments[0]) failed" : output.error)
        }
        return output
    }

    // MARK: - Changes

    private struct Status {
        var branch = ""
        var untracked: [String] = [], conflicts: [String] = [], changed: [String] = []
    }

    private func status() async throws -> Status {
        let parts = try await run(["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"]).text
            .split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var status = Status(), index = 0
        while index < parts.count {
            let part = parts[index]
            index += 1
            func path(after fields: Int) -> String {
                String(part.split(separator: " ", maxSplits: fields, omittingEmptySubsequences: false).last ?? "")
            }
            switch part.first {
            case "#": if part.hasPrefix("# branch.head ") { status.branch = String(part.dropFirst(14)) }
            case "?": status.untracked.append(String(part.dropFirst(2)))
            case "u": status.conflicts.append(path(after: 10))
            case "1": status.changed.append(path(after: 8))
            // A rename, whose old name is the next part.
            case "2": status.changed.append(path(after: 9)); index += 1
            default: break
            }
        }
        if status.branch == "(detached)" { status.branch = "" }
        return status
    }

    /// The commit a name stands for, if it is one.
    func commit(_ name: String) async -> String? {
        guard !name.hasPrefix("-") else { return nil }
        let found = await git.run(["rev-parse", "--verify", "--quiet", name + "^{commit}"], in: root)
        return found.status == 0 ? found.text.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    /// What is different from the last commit or, with a base, since this
    /// branch left it.
    func changes(since base: String?) async throws -> [String: Any] {
        let status = try await status()
        var from: String
        if let base {
            guard let commit = await commit(base) else { throw CommandError("There is no branch or commit called \(base).") }
            let shared = await git.run(["merge-base", commit, "HEAD"], in: root)
            from = shared.status == 0 ? shared.text.trimmingCharacters(in: .whitespacesAndNewlines) : commit
        } else if let head = await commit("HEAD") {
            from = head
        } else {
            // Nothing committed yet, so everything is new.
            from = try await run(["hash-object", "-t", "tree", "/dev/null"]).text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let patch = try await run(["diff"] + Self.patch + [from, "--"])

        var budget = 4 << 20
        let added: [[String: Any]] = status.untracked.map { path in
            var entry: [String: Any] = ["path": path]
            if !path.hasSuffix("/"), let text = readable(path, limit: min(budget, 512 << 10)) {
                budget -= text.utf8.count
                entry["text"] = text
            }
            return entry
        }
        return [
            "patch": patch.text, "isCut": patch.isCut, "untracked": added, "conflicts": status.conflicts,
            "branch": status.branch, "base": base ?? "",
        ]
    }

    /// The text of a file, or nil if it is something else or too long.
    private func readable(_ path: String, limit: Int) -> String? {
        let url = URL(fileURLWithPath: root).appendingPathComponent(path)
        // Not following links: one could point anywhere, or at a pipe.
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
              values.fileSize ?? .max <= limit, let data = try? Data(contentsOf: url), !data.prefix(8000).contains(0) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Files

    func files() async throws -> [String: Any] {
        async let status = status()
        let listed = try await run(["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--deduplicate"])
        let paths = listed.text.split(separator: "\0").map(String.init)
        let now = try await status
        let limit = 20000
        return [
            "paths": Array(paths.prefix(limit)), "isCut": listed.isCut || paths.count > limit,
            "changed": now.changed + now.conflicts, "added": now.untracked,
        ]
    }

    /// One file as it is on disk.
    func file(_ path: String) throws -> [String: Any] {
        // The same folder can have two names, as /tmp does.
        let top = URL(fileURLWithPath: root).standardizedFileURL
        let url = top.appendingPathComponent(path).standardizedFileURL
        guard url.path.hasPrefix(top.path + "/") else { throw CommandError("\(path) is outside this project.") }
        guard FileManager.default.fileExists(atPath: url.path) else { throw CommandError("\(path) has been deleted.") }
        var entry: [String: Any] = ["path": path, "address": QuietPage.address(of: url.path)]
        if let text = readable(path, limit: 1 << 20) { entry["text"] = text }
        return entry
    }

    // MARK: - History

    private static let commitFormat = "%H%x1f%h%x1f%an%x1f%at%x1f%B"

    private static func commit(_ text: Substring) -> [String: Any]? {
        let fields = text.split(separator: "\u{1f}", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 5 else { return nil }
        return ["id": fields[0], "short": fields[1], "author": fields[2], "time": Int(fields[3]) ?? 0, "message": fields[4]]
    }

    func history(count: Int) async throws -> [String: Any] {
        guard await commit("HEAD") != nil else { return ["commits": [], "hasMore": false] }
        let log = try await run(["log", "-z", "--no-color", "--no-show-signature", "-n", "\(count + 1)", "--format=" + Self.commitFormat])
        let commits = log.text.split(separator: "\0").compactMap(Self.commit)
        return ["commits": Array(commits.prefix(count)), "hasMore": commits.count > count]
    }

    func show(commit id: String) async throws -> [String: Any] {
        guard let id = await commit(id) else { throw CommandError("That commit isn't here any more.") }
        // Against the first parent, so a merge shows what it brought in.
        let shown = try await run(
            ["show", "--no-show-signature", "--diff-merges=first-parent", "--format=" + Self.commitFormat + "%x1e"] + Self.patch + [id, "--"]
        )
        let parts = shown.text.split(separator: "\u{1e}", maxSplits: 1, omittingEmptySubsequences: false)
        var entry = Self.commit(parts[0]) ?? [:]
        entry["patch"] = parts.count > 1 ? String(parts[1]) : ""
        entry["isCut"] = shown.isCut
        return entry
    }

}
