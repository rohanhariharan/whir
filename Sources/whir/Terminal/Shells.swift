import AppKit

/// The shells on this Mac, which one a new terminal runs, and how to start each
/// so it says where its commands begin and end.
enum Shells {
    /// From /etc/shells, and the usual places Homebrew puts shells that don't
    /// add themselves there. The first of each name wins.
    static var installed: [String] {
        let listed = ((try? String(contentsOfFile: "/etc/shells", encoding: .utf8)) ?? "")
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("/") }
        let brewed = ["/opt/homebrew/bin", "/usr/local/bin"].flatMap { folder in
            ["bash", "fish", "nu", "pwsh", "elvish", "xonsh"].map { "\(folder)/\($0)" }
        }
        var names = Set<String>()
        return (listed + brewed).filter { path in
            FileManager.default.isExecutableFile(atPath: path) && names.insert(path).inserted
        }
    }

    /// What a new terminal runs when nothing else was asked for.
    static var preferred: String {
        Preferences.shell.flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? TerminalSession.shell
    }

    /// A shell by its path, or by name from those installed: `fish`, `bash`.
    static func find(_ name: String) -> String? {
        if name.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        let all = installed
        // The newer one Homebrew put there before the one macOS comes with.
        return all.reversed().first { ($0 as NSString).lastPathComponent == name }
    }

    static func name(of shell: String) -> String { (shell as NSString).lastPathComponent }

    /// How to start a shell on this Mac. Ones Whir knows are told to mark their
    /// commands; any other just starts as a login shell.
    static func startup(for shell: String) -> (arguments: [String]?, environment: [String: String], marks: Bool) {
        let folder = CommandLink.startupFolder
        let file = { (name: String) in folder.appendingPathComponent(name).path }
        switch name(of: shell) {
        case "zsh" where FileManager.default.fileExists(atPath: file("zsh/.zshenv")):
            // zsh reads its startup files from here, and ours reads yours.
            return (nil, ["ZDOTDIR": file("zsh")], true)
        case "bash" where FileManager.default.fileExists(atPath: file("bash/whir.bash")):
            // A login shell ignores --rcfile, so ours reads the login files itself.
            return (["--rcfile", file("bash/whir.bash"), "-i"], [:], true)
        case "fish" where FileManager.default.fileExists(atPath: file("fish/whir.fish")):
            let quoted = "'" + file("fish/whir.fish").replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
            return (["-l", "-C", "source \(quoted)"], [:], true)
        default:
            return (nil, [:], false)
        }
    }
}

/// "New Session With", in the File menu and on the + button: a session running
/// any shell on this Mac.
final class ShellsMenu: NSObject, NSMenuDelegate {
    private let tabs: () -> TabHost?
    let menu = NSMenu(title: "New Session With")

    init(_ tabs: @escaping () -> TabHost?) {
        self.tabs = tabs
        super.init()
        menu.delegate = self
    }

    /// Each shell's name, and where it is when two share one.
    static var choices: [(title: String, path: String)] {
        let all = Shells.installed
        return all.map { path in
            let name = Shells.name(of: path)
            let shared = all.filter { Shells.name(of: $0) == name }.count > 1
            return (shared ? "\(name) (\((path as NSString).deletingLastPathComponent))" : name, path)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let preferred = Shells.preferred
        for choice in Self.choices {
            let item = menu.addItem(withTitle: choice.title, action: #selector(open(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.path
            item.state = choice.path == preferred ? .on : .off
        }
    }

    @objc private func open(_ sender: NSMenuItem) {
        tabs()?.addSession(shell: sender.representedObject as? String)
    }
}
