import SwiftUI

struct BehaviorSettings: View {
    @ObservedObject private var updates = Updates.shared
    @State private var opener = Preferences.fileOpener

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
