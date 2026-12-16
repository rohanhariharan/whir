import Foundation

/// GitHub, by way of its own `gh`. Whir never sees a password or a token: gh
/// keeps those, and answers only what is asked here.
enum GitHub {
    enum Problem: Error {
        case notInstalled, signedOut, notOnGitHub
        case other(String)
    }

    private static func run(_ arguments: [String], in folder: String) async throws -> Data {
        guard let gh = Tool.gh else { throw Problem.notInstalled }
        let output = await gh.run(arguments, in: folder)
        if output.status == 0 { return output.data }
        let error = output.error
        // This one suggests signing in too, which wouldn't help.
        if error.contains("no git remotes") || error.contains("none of the git remotes") { throw Problem.notOnGitHub }
        // 4 is how gh says it needs an account.
        if output.status == 4 || error.contains("gh auth login") || error.contains("HTTP 401") { throw Problem.signedOut }
        throw Problem.other(error.isEmpty ? "gh didn't answer." : error)
    }

    private static func json(_ data: Data) throws -> Any {
        do { return try JSONSerialization.jsonObject(with: data) } catch { throw Problem.other("gh gave an answer Whir doesn't understand.") }
    }

    static func isSignedIn(in folder: String) async -> Bool {
        await Tool.gh?.run(["auth", "status"], in: folder).status == 0
    }

    static func pulls(in folder: String) async throws -> [String: Any] {
        async let me = run(["api", "user", "--jq", ".login"], in: folder)
        let list = try json(await run([
            "pr", "list", "--limit", "50", "--json",
            "number,title,author,headRefName,isDraft,reviewDecision,statusCheckRollup,updatedAt,reviewRequests,additions,deletions",
        ], in: folder))
        let login = (try? await me).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        return ["pulls": list, "me": login ?? ""]
    }

    static func pull(_ number: Int, in folder: String) async throws -> [String: Any] {
        async let diff = run(["pr", "diff", "\(number)", "--color", "never"], in: folder)
        var pull = try json(await run([
            "pr", "view", "\(number)", "--json",
            "number,title,body,author,url,headRefName,baseRefName,state,isDraft,reviewDecision,statusCheckRollup,updatedAt,latestReviews,reviewRequests,mergeable,labels,comments",
        ], in: folder)) as? [String: Any] ?? [:]
        // GitHub won't send a diff that is too long. The rest is still of use.
        do { pull["patch"] = String(decoding: try await diff, as: UTF8.self) }
        catch let Problem.other(message) { pull["patch"] = ""; pull["patchProblem"] = message }
        return pull
    }
}
