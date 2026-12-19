import SwiftUI

struct BehaviorSettings: View {
    @ObservedObject private var updates = Updates.shared
    @State private var quitting = Preferences.quitting
    @State private var opener = Preferences.fileOpener
    @State private var reopens = Preferences.reopensAgents
    @State private var asksBeforeClosing = Preferences.asksBeforeClosing
    @State private var clipboard = Preferences.clipboardReading

    private var status: String {
        if updates.isChecking { return "Checking…" }
        if let problem = updates.problem { return problem }
        if updates.available != nil { return "A newer version is ready. Put it in Applications in place of this one." }
        guard let last = updates.lastCheck else { return "Not checked yet." }
        return "Up to date. Last checked \(last.formatted(date: .abbreviated, time: .shortened))."
    }

    var body: some View {
        Form {
            Section {
                Picker(selection: $opener) {
                    Text("Whir’s viewer").tag(Preferences.FileOpener.viewer)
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
                        detail: "Terminals you keep carry on without a window, and are here when you open Whir again. Restarting your Mac stops them, and they start again in their folders."
                    )
                }
                .onChange(of: quitting) { _, value in Preferences.quitting = value }
                Toggle(isOn: $reopens) {
                    SettingLabel(
                        title: "Reopen agents after a restart",
                        detail: "Panes come back in their folders, and Claude Code and OpenCode carry on the conversation they had open."
                    )
                }
                .onChange(of: reopens) { _, value in Preferences.reopensAgents = value }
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
            }
            if let version = updates.version {
                Section("Updates") {
                    LabeledContent {
                        if let newer = updates.available {
                            Button("Download \(newer)") { updates.openPage() }
                        } else {
                            Button("Check Now") { Task { await updates.check() } }.disabled(updates.isChecking)
                        }
                    } label: {
                        SettingLabel(title: "Whir \(version)", detail: status)
                    }
                    Toggle(isOn: $updates.isAutomatic) {
                        SettingLabel(
                            title: "Check every day",
                            detail: "Whir asks ptype.app for the newest version number, and nothing else."
                        )
                    }
                }
            }
        }
    }
}
