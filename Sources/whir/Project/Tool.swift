import Foundation

/// A program Whir runs for itself, out of sight: git, or GitHub's gh.
struct Tool {
    let url: URL

    static let git = find("git")
    /// Looked for each time, since it may be installed while Whir is open.
    static var gh: Tool? { find("gh") }

    /// An app opened from Finder doesn't have the PATH your shell does.
    private static let folders = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        + ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", NSHomeDirectory() + "/.local/bin", "/usr/bin"]

    private static func find(_ name: String) -> Tool? {
        for folder in folders {
            let path = folder + "/" + name
            guard path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else { continue }
            // Without Apple's developer tools this one only offers to install them.
            if path == "/usr/bin/git", !hasDeveloperTools { continue }
            return Tool(url: URL(fileURLWithPath: path))
        }
        return nil
    }

    private static let hasDeveloperTools: Bool = {
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        check.arguments = ["-p"]
        check.standardOutput = FileHandle.nullDevice
        check.standardError = FileHandle.nullDevice
        guard (try? check.run()) != nil else { return false }
        check.waitUntilExit()
        return check.terminationStatus == 0
    }()

    struct Output {
        var status: Int32 = -1
        var data = Data()
        var error = ""
        /// There was more than we were willing to take.
        var isCut = false
        var text: String { String(decoding: data, as: UTF8.self) }
    }

    func run(_ arguments: [String], in folder: String, limit: Int = 12 << 20, timeout: TimeInterval = 30) async -> Output {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: work(arguments, in: folder, limit: limit, timeout: timeout))
            }
        }
    }

    private func work(_ arguments: [String], in folder: String, limit: Int, timeout: TimeInterval) -> Output {
        let process = Process(), out = Pipe(), err = Pipe()
        process.executableURL = url
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        var environment = ProcessInfo.processInfo.environment
        // Whir may itself have been started from inside some other project.
        for key in environment.keys where key.hasPrefix("GIT_") && key != "GIT_SSH_COMMAND" { environment[key] = nil }
        environment.merge([
            // Only ever look: no lock that would make your own commit fail.
            "GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_TERMINAL_PROMPT": "0", "GIT_PAGER": "cat", "GH_PAGER": "cat",
            "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1", "LC_ALL": "en_US.UTF-8",
            "PATH": Self.folders.joined(separator: ":"),
        ]) { $1 }
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err
        var result = Output()
        do { try process.run() } catch {
            result.error = error.localizedDescription
            return result
        }
        let stop = DispatchWorkItem {
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)

        // Both at once: a full pipe nobody reads would stop it for good.
        let group = DispatchGroup()
        var complaint = Data()
        DispatchQueue.global().async(group: group) {
            while case let part = err.fileHandleForReading.availableData, !part.isEmpty {
                if complaint.count < 64 << 10 { complaint.append(part) }
            }
        }
        while case let part = out.fileHandleForReading.availableData, !part.isEmpty {
            if result.data.count + part.count > limit {
                result.isCut = true
                process.terminate()
                break
            }
            result.data.append(part)
        }
        if result.isCut { while !out.fileHandleForReading.availableData.isEmpty {} }
        group.wait()
        process.waitUntilExit()
        if stop.isCancelled == false, process.terminationReason == .uncaughtSignal, !result.isCut {
            complaint = Data("\(url.lastPathComponent) took too long to answer".utf8)
        }
        stop.cancel()
        result.status = process.terminationStatus
        result.error = String(decoding: complaint, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }
}
