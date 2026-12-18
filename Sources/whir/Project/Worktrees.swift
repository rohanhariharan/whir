import Foundation

/// Where a folder is in git, read straight from git's own files: cheap enough
/// to ask every time the list of agents is drawn.
struct Checkout: Equatable {
    /// The top of this copy of the project.
    var root: String
    /// The project's name, which for a linked worktree isn't its folder's.
    var project: String
    /// Empty when no branch is checked out.
    var branch: String
    /// A second copy, made with `git worktree`.
    var isLinked: Bool

    private static var known: [String: (found: Checkout?, at: Date)] = [:]

    static func of(_ folder: String) -> Checkout? {
        if let last = known[folder], Date().timeIntervalSince(last.at) < 2 { return last.found }
        if known.count > 200 { known = [:] }
        let found = read(folder)
        known[folder] = (found, Date())
        return found
    }

    private static func read(_ folder: String) -> Checkout? {
        var root = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
        while true {
            let mark = root.appendingPathComponent(".git")
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: mark.path, isDirectory: &isFolder) {
                var records = mark
                if !isFolder.boolValue {
                    // `gitdir: /shop/.git/worktrees/fix`
                    guard let line = text(of: mark), line.hasPrefix("gitdir: ") else { return nil }
                    records = URL(fileURLWithPath: String(line.dropFirst(8)), relativeTo: root).standardizedFileURL
                }
                guard let head = text(of: records.appendingPathComponent("HEAD")) else { return nil }
                let isLinked = !isFolder.boolValue && records.deletingLastPathComponent().lastPathComponent == "worktrees"
                var project = root.lastPathComponent
                if isLinked {
                    let shared = records.deletingLastPathComponent().deletingLastPathComponent()
                    project = shared.lastPathComponent == ".git" ? shared.deletingLastPathComponent().lastPathComponent : shared.lastPathComponent
                }
                let branch = head.hasPrefix("ref: refs/heads/") ? String(head.dropFirst(16)) : ""
                return Checkout(root: root.path, project: project, branch: branch, isLinked: isLinked)
            }
            guard root.path != "/" else { return nil }
            root.deleteLastPathComponent()
        }
    }

    private static func text(of url: URL) -> String? {
        (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The copies of one project, each with a branch of its own, so agents can work
/// on it side by side.
struct Worktrees {
    struct Tree: Equatable {
        var path: String
        var branch = ""
        var isMain = false
        /// Whir made it, along with its branch.
        var isOurs = false
        /// The branch it goes back into.
        var base = ""
    }

    /// What would be lost with a worktree, and what there is to merge.
    struct Standing: Equatable {
        /// Files with changes nobody has committed.
        var uncommitted: Int
        /// Commits its base doesn't have.
        var ahead: Int
        /// The commit it is at.
        var tip: String

        var isSafe: Bool { uncommitted == 0 && ahead == 0 }

        /// "3 commits and 1 changed file"
        var words: String {
            var parts: [String] = []
            if ahead > 0 { parts.append("\(ahead) commit\(ahead == 1 ? "" : "s")") }
            if uncommitted > 0 { parts.append("\(uncommitted) changed file\(uncommitted == 1 ? "" : "s")") }
            return parts.joined(separator: " and ")
        }
    }

    /// The project's own folder, where it was cloned.
    let main: String
    /// The copy that was asked about.
    let here: String
    private let git: Tool

    static func find(in folder: String) async throws -> Worktrees {
        let repository = try await Repository.find(in: folder)
        guard let git = Tool.git else { throw CommandError("git isn't installed") }
        let listed = await git.run(["worktree", "list", "--porcelain", "-z"], in: repository.root)
        guard listed.status == 0, let first = parse(listed.text).first else { throw CommandError(listed.error.isEmpty ? "git worktree failed" : listed.error) }
        return Worktrees(main: first.path, here: repository.root, git: git)
    }

    /// Where Whir keeps the copies it makes: out of the project, so nothing
    /// there has to ignore them, and on a path with no spaces in it.
    static var folder: String {
        ProcessInfo.processInfo.environment["WHIR_WORKTREES"] ?? NSHomeDirectory() + "/.whir/worktrees"
    }

    private static func parse(_ text: String) -> [Tree] {
        var trees: [Tree] = []
        for line in text.split(separator: "\0", omittingEmptySubsequences: true) {
            if line.hasPrefix("worktree ") { trees.append(Tree(path: String(line.dropFirst(9)), isMain: trees.isEmpty)) }
            if line.hasPrefix("branch refs/heads/"), !trees.isEmpty { trees[trees.count - 1].branch = String(line.dropFirst(18)) }
        }
        return trees
    }

    @discardableResult
    private func run(_ arguments: [String], in folder: String? = nil) async throws -> String {
        // A large project takes a while to copy out.
        let output = await git.run(["-c", "core.fsmonitor=false", "-c", "core.quotepath=false"] + arguments, in: folder ?? main, timeout: 600)
        guard output.status == 0 else {
            let said = output.error.isEmpty ? output.text.trimmingCharacters(in: .whitespacesAndNewlines) : output.error
            throw CommandError(said.isEmpty ? "git \(arguments[0]) failed" : said)
        }
        return output.text.trimmingCharacters(in: .newlines)
    }

    private func works(_ arguments: [String], in folder: String? = nil) async -> Bool { (try? await run(arguments, in: folder)) != nil }
    private func isBranch(_ name: String) async -> Bool { await works(["show-ref", "--verify", "--quiet", "refs/heads/" + name]) }

    // MARK: - Looking

    func all() async throws -> [Tree] {
        var trees = Self.parse(try await run(["worktree", "list", "--porcelain", "-z"]))
        let home = trees.first?.branch ?? ""
        for index in trees.indices.dropFirst() where !trees[index].branch.isEmpty {
            let noted = try? await run(["config", "--get", "branch.\(trees[index].branch).whir-base"])
            trees[index].isOurs = noted != nil
            trees[index].base = home
            if let noted, await isBranch(noted) { trees[index].base = noted }
        }
        return trees
    }

    /// By its branch, or the folder it is in.
    func tree(_ name: String) async throws -> Tree {
        let trees = try await all()
        // git gives the real path, and tidying one up can change it: /private/tmp
        // becomes /tmp.
        guard let found = trees.first(where: { $0.branch == name }) ?? trees.first(where: { $0.path == name }) else { throw CommandError("there is no worktree for \(name); see `whir worktree`") }
        return found
    }

    func standing(of tree: Tree) async throws -> Standing {
        let tip = try await run(["rev-parse", "HEAD"], in: tree.path)
        let changed = try await run(["status", "--porcelain", "-z", "--no-renames", "--untracked-files=all"], in: tree.path)
        // Whatever no other branch has would be gone if this one were.
        let beyond = tree.base.isEmpty
            ? ["--not", "--exclude=" + (tree.branch.isEmpty ? "*/" : tree.branch), "--branches"] : ["--not", "refs/heads/" + tree.base]
        let ahead = try await run(["rev-list", "--count", tip] + beyond)
        return Standing(uncommitted: changed.split(separator: "\0").count, ahead: Int(ahead) ?? 0, tip: tip)
    }

    // MARK: - Making

    /// What was typed, as a branch can be called: "Fix the checkout" becomes
    /// fix-the-checkout.
    static func branchName(from words: String) -> String {
        words.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace).joined(separator: "-")
    }

    /// "claude-1", or the first number after it that isn't taken.
    func freeName(_ stem: String) async -> String {
        for number in 1...500 where await !isBranch("\(stem)-\(number)") { return "\(stem)-\(number)" }
        return "\(stem)-\(UUID().uuidString.prefix(6).lowercased())"
    }

    /// The branch a new worktree starts from and goes back into: the one you
    /// are on or, inside a worktree Whir made, the one that came from.
    func startingBranch() async throws -> String {
        let trees = try await all()
        guard let tree = trees.first(where: { $0.path == here }) else { return trees.first?.branch ?? "" }
        return tree.isOurs ? tree.base : tree.branch
    }

    func add(_ branch: String, from start: String? = nil) async throws -> Tree {
        guard !branch.isEmpty else { throw CommandError("give the branch a name", status: .usage) }
        guard await works(["check-ref-format", "--branch", branch]), !branch.hasPrefix("-") else { throw CommandError("a branch can't be called '\(branch)'") }
        guard await !isBranch(branch) else { throw CommandError("there is already a branch called \(branch)") }
        var base = start ?? ""
        if start == nil { base = try await startingBranch() }
        let from = base.isEmpty ? "HEAD" : base
        guard !from.hasPrefix("-"), let commit = try? await run(["rev-parse", "--verify", "--quiet", from + "^{commit}"], in: here) else {
            throw CommandError(start == nil ? "this project has no commits yet; make the first one, then try again" : "there is no branch or commit called \(from)")
        }

        let name = branch.replacingOccurrences(of: "/", with: "-")
        let parent = Self.folder + "/" + (main as NSString).lastPathComponent.split(whereSeparator: \.isWhitespace).joined(separator: "-")
        var path = parent + "/" + name, number = 2
        while FileManager.default.fileExists(atPath: path) { path = parent + "/\(name)-\(number)"; number += 1 }
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        try await run(["worktree", "add", "--quiet", "--no-track", "-b", branch, path, commit])
        // Beside the branch, so it goes when the branch does.
        if await !isBranch(base) { base = "" }
        try await run(["config", "branch.\(branch).whir-base", base])
        return try await all().first { $0.branch == branch } ?? Tree(path: path, branch: branch, isOurs: true, base: base)
    }

    // MARK: - Finishing

    /// Put its commits into the branch it came from. Nothing is touched unless
    /// all of it can go in.
    @discardableResult
    func merge(_ tree: Tree) async throws -> Standing {
        guard !tree.isMain else { throw CommandError("that is the project itself, not a worktree of it") }
        guard !tree.branch.isEmpty else { throw CommandError("no branch is checked out there, so there is nothing to merge by name") }
        guard !tree.base.isEmpty else { throw CommandError("there is no branch to merge \(tree.branch) into") }
        let standing = try await standing(of: tree)
        guard standing.uncommitted == 0 else {
            throw CommandError("\(tree.branch) has \(Standing(uncommitted: standing.uncommitted, ahead: 0, tip: "").words) that isn't committed; commit first, then merge")
        }
        guard standing.ahead > 0 else { throw CommandError("\(tree.base) already has everything in \(tree.branch)") }
        guard let home = try await all().first(where: { $0.branch == tree.base })?.path else {
            throw CommandError("\(tree.base) isn't checked out anywhere, so there is nowhere to merge; check it out first")
        }
        if await works(["rev-parse", "--verify", "--quiet", "MERGE_HEAD"], in: home) {
            throw CommandError("\(tree.base) is in the middle of another merge; finish that first")
        }
        // Tried out of sight first, so a conflict is never left in your files.
        let trial = await git.run(["merge-tree", "--write-tree", "refs/heads/" + tree.base, standing.tip], in: main, timeout: 120)
        if trial.status == 1 {
            throw CommandError("\(tree.branch) conflicts with \(tree.base); merge \(tree.base) into \(tree.branch) and settle it there, then try again")
        }
        do { try await run(["merge", "--no-edit", "refs/heads/" + tree.branch, "-m", "Merge branch '\(tree.branch)'"], in: home) } catch {
            // Only ever our own: there was none a moment ago.
            if await works(["rev-parse", "--verify", "--quiet", "MERGE_HEAD"], in: home) { _ = await works(["merge", "--abort"], in: home) }
            throw error
        }
        return standing
    }

    /// Delete the copy and, if Whir made it, its branch. Work that is nowhere
    /// else stops this unless `discarding`.
    func remove(_ tree: Tree, discarding: Bool) async throws {
        guard !tree.isMain else { throw CommandError("that is the project itself, not a worktree of it") }
        let standing = try await standing(of: tree)
        // A branch of your own stays, and its commits with it.
        let lost = Standing(uncommitted: standing.uncommitted, ahead: tree.isOurs || tree.branch.isEmpty ? standing.ahead : 0, tip: standing.tip)
        guard discarding || lost.isSafe else { throw CommandError("\(tree.branch) has \(lost.words) that \(tree.base.isEmpty ? "no other branch" : tree.base) doesn't") }
        // Without --force git looks once more for itself.
        try await run(["worktree", "remove"] + (discarding ? ["--force"] : []) + [tree.path])
        guard tree.isOurs, let tip = try? await run(["rev-parse", "refs/heads/" + tree.branch]), tip == standing.tip else { return }
        try await run(["branch", "--quiet", "-D", tree.branch])
    }
}
