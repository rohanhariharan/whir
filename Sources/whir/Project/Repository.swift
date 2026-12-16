import Foundation

/// A git project, only ever looked at. Everything comes back ready for the page
/// to draw: see Resources/project.js.
struct Repository {
    let root: String
    /// Where to watch. The records of a linked worktree are kept elsewhere.
    let watched: [String]
    /// Where git keeps its records for this checkout.
    private let records: String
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
        let folders = records.text.split(separator: "\n").map(String.init)
        let others = Set(folders).filter { !$0.hasPrefix(root + "/") }
        return Repository(root: root, watched: [root] + others, records: folders.first ?? root + "/.git", git: git)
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
        var branch = "", upstream = "", ahead = 0, behind = 0
        /// In the index, all of it or part of it.
        var staged: [String: String] = [:]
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
            func changed(_ path: String) {
                status.changed.append(path)
                let state = Array(part.dropFirst(2).prefix(2))
                if state.count == 2, state[0] != "." { status.staged[path] = state[1] == "." ? "staged" : "partly staged" }
            }
            switch part.first {
            case "#":
                if part.hasPrefix("# branch.head ") { status.branch = String(part.dropFirst(14)) }
                if part.hasPrefix("# branch.upstream ") { status.upstream = String(part.dropFirst(18)) }
                if part.hasPrefix("# branch.ab ") {
                    let counts = part.dropFirst(12).split(separator: " ").compactMap { Int($0) }
                    if counts.count == 2 { (status.ahead, status.behind) = (counts[0], -counts[1]) }
                }
            case "?": status.untracked.append(String(part.dropFirst(2)))
            case "u": status.conflicts.append(path(after: 10))
            case "1": changed(path(after: 8))
            // A rename, whose old name is the next part.
            case "2": changed(path(after: 9)); index += 1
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
            "branch": status.branch, "base": base ?? "", "staged": status.staged,
            "upstream": status.upstream, "ahead": status.ahead, "behind": status.behind,
        ]
    }

    /// What has changed, and how things stand around it.
    func overview(since base: String?) async throws -> [String: Any] {
        async let changes = changes(since: base)
        async let last = try? log(["-n", "1", "HEAD", "--"])
        async let stashes = try? run(["stash", "list", "--no-color", "--no-show-signature", "--format=" + Self.commitFormat])
        var entry = try await changes
        entry["last"] = await last?.first
        entry["stashes"] = await stashes.map { Self.commits($0.text) } ?? []
        entry["operation"] = operation ?? ""
        return entry
    }

    /// What git is in the middle of.
    private var operation: String? {
        let marks = [
            ("rebase-merge", "Rebase"), ("rebase-apply", "Rebase"), ("MERGE_HEAD", "Merge"), ("CHERRY_PICK_HEAD", "Cherry-pick"),
            ("REVERT_HEAD", "Revert"), ("BISECT_LOG", "Bisect"),
        ]
        return marks.first { FileManager.default.fileExists(atPath: records + "/" + $0.0) }?.1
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
        async let changes = changes(since: nil)
        let listed = try await run(["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--deduplicate"])
        let paths = listed.text.split(separator: "\0").map(String.init)
        let limit = 20000
        return [
            "paths": Array(paths.prefix(limit)), "isCut": listed.isCut || paths.count > limit,
            "name": (root as NSString).lastPathComponent, "changes": try await changes,
        ]
    }

    // MARK: - History

    /// %x1e starts a commit, and whatever git adds about it comes last.
    private static let commitFormat = "%x1e" + ["%H", "%h", "%an", "%at", "%P", "%D", "%B", ""].joined(separator: "%x1f")

    private static func commits(_ text: String) -> [[String: Any]] {
        text.split(separator: "\u{1e}").compactMap { record in
            let fields = record.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 8 else { return nil }
            func changed(_ word: String) -> Int {
                fields.last!.firstMatch(of: try! Regex("(\\d+) \(word)")).flatMap { Int($0[1].substring ?? "") } ?? 0
            }
            return [
                "id": fields[0], "short": fields[1], "author": fields[2], "time": Int(fields[3]) ?? 0,
                "parents": fields[4].split(separator: " ").map(String.init),
                "refs": fields[5].components(separatedBy: ", ").filter { !$0.isEmpty },
                "message": fields[6], "added": changed("insertion"), "removed": changed("deletion"),
            ]
        }
    }

    private func log(_ arguments: [String]) async throws -> [[String: Any]] {
        let format = ["--no-color", "--no-show-signature", "--decorate=short", "--format=" + Self.commitFormat]
        // In a partial clone the sizes may not be here, and the list still is.
        if let full = try? await run(["log", "--shortstat", "--no-ext-diff", "--no-textconv"] + format + arguments) { return Self.commits(full.text) }
        return Self.commits(try await run(["log"] + format + arguments).text)
    }

    /// The commits only this Mac has, of a branch that is followed somewhere.
    private func unpushed(_ ref: String) async -> [String] {
        let found = await git.run(Self.settings + ["rev-list", "-n", "1000", "\(ref)@{upstream}..\(ref)", "--"], in: root)
        return found.status == 0 ? found.text.split(separator: "\n").map(String.init) : []
    }

    /// The history of a branch, or of where you are.
    func history(of branch: String? = nil, count: Int) async throws -> [String: Any] {
        let ref = branch.map { "refs/heads/" + $0 } ?? "HEAD"
        guard await commit(ref) != nil else { return ["commits": [], "hasMore": false, "unpushed": []] }
        // `HEAD@{upstream}` is the branch's, and so is a short name's.
        async let unpushed = unpushed(branch ?? "HEAD")
        let commits = try await log(["-n", "\(count + 1)", ref, "--"])
        return [
            "commits": Array(commits.prefix(count)), "hasMore": commits.count > count,
            "unpushed": await unpushed, "branch": branch ?? "",
        ]
    }

    func branches() async throws -> [String: Any] {
        let fields = ["HEAD", "refname:short", "upstream:short", "upstream:track,nobracket", "committerdate:unix", "authorname", "contents:subject"]
        let list = try await run([
            "for-each-ref", "--sort=-committerdate", "--count=300", "--format=" + fields.map { "%(\($0))" }.joined(separator: "%1f"), "refs/heads",
        ])
        return ["branches": list.text.split(separator: "\n").compactMap { line -> [String: Any]? in
            let part = line.split(separator: "\u{1f}", maxSplits: 6, omittingEmptySubsequences: false).map(String.init)
            guard part.count == 7 else { return nil }
            return [
                "isCurrent": part[0] == "*", "name": part[1], "upstream": part[2], "track": part[3],
                "time": Int(part[4]) ?? 0, "author": part[5], "subject": part[6],
            ]
        }]
    }

    func show(commit id: String) async throws -> [String: Any] {
        guard let id = await commit(id) else { throw CommandError("That commit isn't here any more.") }
        // Against the first parent, so a merge shows what it brought in.
        let shown = try await run(
            ["show", "--no-show-signature", "--diff-merges=first-parent", "--decorate=short", "--format=" + Self.commitFormat] + Self.patch + [id, "--"]
        )
        // The patch can hold anything, so only what is before it is taken apart.
        let parts = shown.text.split(separator: "\u{1f}", maxSplits: 7, omittingEmptySubsequences: false)
        var entry = Self.commits(parts.prefix(7).joined(separator: "\u{1f}") + "\u{1f}").first ?? [:]
        entry["patch"] = parts.count > 7 ? String(parts[7]) : ""
        entry["isCut"] = shown.isCut
        return entry
    }

}
