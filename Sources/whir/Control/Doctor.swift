import Darwin
import Foundation

/// `jet doctor`: whether the pieces on this Mac fit together, and what to do
/// about the ones that don't. It looks from outside, so it works with no Jet
/// running too.
enum Doctor {
    private struct Finding {
        var ok = true
        var text: String
    }

    static func run(json: Bool) -> Int32 {
        let environment = ProcessInfo.processInfo.environment
        var findings = [Finding(text: "this is whir \(Client.name(of: Client.version))")]
        func good(_ text: String) { findings.append(Finding(text: text)) }
        func bad(_ text: String) { findings.append(Finding(ok: false, text: text)) }

        let response = Client.ask(["status"])
        if let app = Client.object(response) {
            let name = Client.name(of: app)
            if name == Client.name(of: Client.version) { good("the app is running, as process \(app["pid"] ?? "?")") }
            else { bad("the app that is running is \(name); quit and open it again to match") }
            if let pane = Control.value(Control.paneVariable, in: environment) {
                if (app["panes"] as? [String])?.contains(pane) == true { good("this is pane \(pane)") }
                else { bad("this says it is pane \(pane), which the app doesn't have") }
            }
            switch app["notifications"] as? String {
            case "blocked": bad("macOS is blocking notifications from Jet; allow them in System Settings, under Notifications")
            case "off": good("notifications are turned off in Jet's settings")
            default: good("notifications are on")
            }
        } else if let error = response?.error {
            bad(error.hasPrefix("no command called")
                ? "the app that is running is older than this command; quit and open it again to match" : error)
        } else {
            bad("the app isn't running, or isn't answering at \(Control.socketPath)")
        }

        let shell = Shells.name(of: Shells.preferred)
        let places = ["zsh": "zsh/.zshenv", "bash": "bash/whir.bash", "fish": "fish/whir.fish"]
        if let place = places[shell] {
            let startup = URL(fileURLWithPath: Control.socketPath).deletingLastPathComponent().appendingPathComponent(place)
            let ours = Bundle.module.url(forResource: "shell", withExtension: shell).flatMap { try? Data(contentsOf: $0) }
            if ours != nil, (try? Data(contentsOf: startup)) == ours { good("\(shell) says how each command ended") }
            else { bad("\(shell)'s startup file for Jet is missing or old; opening Jet again writes it") }
        } else {
            good("your shell is \(shell); only zsh, bash and fish say how each command ended")
        }

        let skill = Client.skillFile(in: Client.skillFolder)
        if let text = try? String(contentsOf: skill, encoding: .utf8) {
            if text == Client.guide { good("the skill for Claude Code is up to date") }
            else { bad("the skill for Claude Code is from another version; `jet skill install` replaces it") }
        } else {
            good("the skill for Claude Code isn't installed; `jet skill install` does that")
        }

        let left = removeLeftovers()
        if left > 0 { good("removed \(left) \(left == 1 ? "socket" : "sockets") left by copies of Jet that are gone") }

        // Not being able to run boxes isn't a fault: they are something extra.
        if let reason = Boxes.unavailable { good("no boxes here: \(reason)") }
        else {
            let running = Boxes.running().count
            good("boxes can run here; \(running == 0 ? "none is" : running == 1 ? "1 is" : "\(running) are") running")
        }
        if json { Client.printJSON(findings.map { ["ok": $0.ok, "text": $0.text] as [String: Any] }) }
        else { for finding in findings { print((finding.ok ? "ok   " : "fix  ") + finding.text) } }
        return findings.allSatisfy(\.ok) ? 0 : 1
    }

    /// A second copy listens on a socket with its process's number in the name.
    /// Once that process is gone nobody can ever answer there.
    private static func removeLeftovers() -> Int {
        var count = 0
        for name in (try? FileManager.default.contentsOfDirectory(atPath: Control.directory.path)) ?? [] {
            guard let match = name.wholeMatch(of: #/control-(\d+)\.sock/#), let process = pid_t(match.1),
                  kill(process, 0) == -1, errno == ESRCH else { continue }
            let path = Control.directory.appendingPathComponent(name).path
            if let fd = Control.connect(to: path) { close(fd); continue }
            guard unlink(path) == 0 else { continue }
            // Only goes if it is empty.
            rmdir((path as NSString).deletingPathExtension + ".shells")
            count += 1
        }
        return count
    }
}
