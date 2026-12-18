import Foundation

extension CommandRunner {
    /// `whir worktree`: a copy of the project for each agent.
    func worktree(_ arguments: inout Arguments, _ call: Call) async throws -> Reply {
        let action = arguments.next() ?? "list"
        let folder = call.request.directory
        switch action {
        case "list":
            try arguments.finish()
            let trees = try await Worktrees.find(in: folder)
            var lines: [String] = [], json: [[String: Any]] = []
            for tree in try await trees.all() where !tree.isMain {
                let standing = try? await trees.standing(of: tree)
                let panes = tabs.terminals(in: tree.path).compactMap(\.paneID)
                let state = standing.map { $0.isSafe ? "nothing to merge" : $0.words } ?? "its folder is gone"
                lines.append(([tree.branch.isEmpty ? "(no branch)" : tree.branch, state, (tree.path as NSString).abbreviatingWithTildeInPath] + panes).joined(separator: "  "))
                var entry: [String: Any] = ["branch": tree.branch, "base": tree.base, "directory": tree.path, "panes": panes]
                if let standing { (entry["commits"], entry["uncommitted"]) = (standing.ahead, standing.uncommitted) }
                json.append(entry)
            }
            return Reply(text: lines.joined(separator: "\n"), json: json)

        case "new":
            let from = try arguments.option("--from"), focus = arguments.flag("--focus")
            let command = arguments.command()
            let branch = try arguments.next("branch to make: whir worktree new fix-checkout -- claude")
            try arguments.finish()
            let tree = try await Worktrees.find(in: folder).add(branch, from: from)
            let pane = tabs.openWorktree(tree, running: command, beside: call.request.pane, show: focus)
            return Reply(text: pane, json: ["pane": pane, "branch": tree.branch, "base": tree.base, "directory": tree.path])

        case "merge":
            let name = arguments.next()
            try arguments.finish()
            let trees = try await Worktrees.find(in: folder)
            let tree = try await trees.tree(name ?? trees.here)
            let merged = try await trees.merge(tree)
            return Reply(text: "merged \(merged.words) into \(tree.base)", json: ["branch": tree.branch, "base": tree.base, "commits": merged.ahead])

        case "remove":
            let discards = arguments.flag("--discard")
            let name = try arguments.next("worktree, by its branch")
            try arguments.finish()
            let trees = try await Worktrees.find(in: folder)
            let tree = try await trees.tree(name)
            let caller = call.request.pane.flatMap { tabs.find(pane: $0)?.panel.terminal }
            let inside = tabs.terminals(in: tree.path)
            guard !tree.isMain, !TabHost.holds(tree.path, folder), caller == nil || !inside.contains(where: { $0 === caller }) else {
                throw CommandError("you are in it; run this from \((trees.main as NSString).abbreviatingWithTildeInPath)")
            }
            // A command never stops somebody's program as a side effect.
            if let busy = inside.first(where: { $0.session.foregroundProgram() != nil || $0.editor != nil }) {
                throw CommandError("\(busy.session.foregroundProgram() ?? "an editor") is still running there, in \(busy.paneID ?? "a pane"); close that first")
            }
            let standing = try await trees.standing(of: tree)
            guard discards || standing.uncommitted == 0 && (standing.ahead == 0 || !tree.isOurs && !tree.branch.isEmpty) else {
                throw CommandError("\(tree.branch) has \(standing.words) that would be lost; merge it, or add --discard to lose them")
            }
            await tabs.closeEverything(in: tree.path)
            try await trees.remove(tree, discarding: discards)
            return Reply()

        default:
            throw CommandError("didn't understand '\(action)'; see `whir help`", status: .usage)
        }
    }
}
