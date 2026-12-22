import SwiftUI

struct BehaviorSettings: View {
    @ObservedObject private var updates = Updates.shared
    @ObservedObject private var updater = Updater.shared
    @State private var isDefault = DefaultTerminal.isWhir
    @State private var problem: String?
    @State private var quitting = Preferences.quitting
    @State private var opener = Preferences.fileOpener
    @State private var shell = Preferences.shell ?? ""
    @State private var reopens = Preferences.reopensAgents
    @State private var keepsRemote = Preferences.keepsRemote
    @State private var asksBeforeClosing = Preferences.asksBeforeClosing
    @State private var clipboard = Preferences.clipboardReading
    @State private var blocksAds = Preferences.blocksAds

    private var canInstall: Bool { Updater.canInstall(updates.release) }

    private var status: String {
        switch updater.stage {
        case let .downloading(done): return "Downloading, \(Int(done * 100))%."
        case .installing: return "Installing. Jet will close and open again."
        case .idle: break
        }
        if let problem = updater.problem { return problem }
        if updates.isChecking { return "Checking…" }
        if let problem = updates.problem { return problem }
        if updates.available != nil {
            return canInstall ? "\(updates.available!) is ready. Your terminals keep running while Jet restarts."
                : "A newer version is ready. Put it in Applications in place of this one."
        }
        guard let last = updates.lastCheck else { return "Not checked yet." }
        return "Up to date. Last checked \(last.formatted(date: .abbreviated, time: .shortened))."
    }

    var body: some View {
        Form {
            if DefaultTerminal.canBe {
                Section {
                    LabeledContent {
                        Button(isDefault ? "Use Terminal Instead" : "Make Default") { setDefault(!isDefault) }
                    } label: {
                        SettingLabel(
                            title: isDefault ? "Jet is your default terminal" : "Default terminal",
                            detail: "Scripts you open in Finder, and ssh links, open in \(isDefault ? "Jet" : "your default terminal")."
                        )
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in isDefault = DefaultTerminal.isWhir }
                .alert("That couldn’t be changed", isPresented: .constant(problem != nil)) {
                    Button("OK") { problem = nil }
                } message: {
                    Text(problem ?? "")
                }
            }
            Section {
                Picker(selection: $shell) {
                    Text("Your login shell, \(Shells.name(of: TerminalSession.shell))").tag("")
                    ForEach(ShellsMenu.choices, id: \.path) { Text($0.title).tag($0.path) }
                } label: {
                    SettingLabel(
                        title: "Shell",
                        detail: "New terminals run this. Right-click + for another. zsh, bash and fish mark each command with how it ended."
                    )
                }
                .onChange(of: shell) { _, value in Preferences.shell = value.isEmpty ? nil : value }
                Picker(selection: $opener) {
                    Text("Jet’s viewer").tag(Preferences.FileOpener.viewer)
                    Text("nano").tag(Preferences.FileOpener.nano)
                } label: {
                    SettingLabel(
                        title: "Open files with",
                        detail: opener == .viewer
                            ? "Files you choose in a project open to read, with colours for the language. They follow changes on disk."
                            : "Files you choose in a project open to edit, in a terminal. Press ⌃X to leave nano and close the pane."
                    )
                }
                .onChange(of: opener) { _, value in Preferences.fileOpener = value }
                Picker(selection: $quitting) {
                    Text("Ask if something is running").tag(Preferences.Quitting.ask)
                    Text("Keep terminals running").tag(Preferences.Quitting.keep)
                    Text("Stop everything").tag(Preferences.Quitting.stop)
                } label: {
                    SettingLabel(
                        title: "When you quit",
                        detail: "Terminals you keep carry on without a window, and are here when you open Jet again. Restarting your Mac stops them, and they start again in their folders."
                    )
                }
                .onChange(of: quitting) { _, value in Preferences.quitting = value }
                Toggle(isOn: $reopens) {
                    SettingLabel(
                        title: "Reopen programs after a restart",
                        detail: "Panes come back in their folders. Claude Code and OpenCode carry on their conversations, and programs that tell Jet how (OSC 7577) start again."
                    )
                }
                .onChange(of: reopens) { _, value in Preferences.reopensAgents = value }
                Toggle(isOn: $keepsRemote) {
                    SettingLabel(
                        title: "Keep programs running on other computers",
                        detail: "If the connection drops, they carry on, and are there when you connect again. The other computer needs tmux 3 or newer."
                    )
                }
                .onChange(of: keepsRemote) { _, value in Preferences.keepsRemote = value }
                Toggle(isOn: $asksBeforeClosing) {
                    SettingLabel(
                        title: "Ask before closing a running program",
                        detail: "When you close a pane or session with something still running in it. Commands from agents never ask."
                    )
                }
                .onChange(of: asksBeforeClosing) { _, value in Preferences.asksBeforeClosing = value }
                Picker(selection: $clipboard) {
                    Text("Ask").tag(Preferences.ClipboardReading.ask)
                    Text("Don’t allow").tag(Preferences.ClipboardReading.never)
                } label: {
                    SettingLabel(
                        title: "When a program reads your clipboard",
                        detail: "Editors can ask for what you copied, even over SSH. Copying to your clipboard never asks."
                    )
                }
                .onChange(of: clipboard) { _, value in Preferences.clipboardReading = value }
                Toggle(isOn: $blocksAds) {
                    SettingLabel(
                        title: "Block ads in browser panes",
                        detail: "Stops the big ad and tracking networks. The shield beside an address lets one pane through."
                    )
                }
                .onChange(of: blocksAds) { _, value in Preferences.blocksAds = value }
            }
            if let version = updates.version {
                Section("Updates") {
                    LabeledContent {
                        if let newer = updates.available {
                            Button(canInstall ? "Update and Restart" : "Download \(newer)") { updates.get() }.disabled(updater.stage != .idle)
                        } else {
                            Button("Check Now") { Task { await updates.check() } }.disabled(updates.isChecking)
                        }
                    } label: {
                        SettingLabel(title: "Jet \(version)", detail: status)
                    }
                    Toggle(isOn: $updates.isAutomatic) {
                        SettingLabel(
                            title: "Check every day",
                            detail: "Jet asks ptype.app for the newest version number, and nothing else."
                        )
                    }
                }
            }
        }
    }

    private func setDefault(_ whir: Bool) {
        Task { @MainActor in
            do { try await DefaultTerminal.set(whir: whir) } catch { problem = error.localizedDescription }
            isDefault = DefaultTerminal.isWhir
        }
    }
}
