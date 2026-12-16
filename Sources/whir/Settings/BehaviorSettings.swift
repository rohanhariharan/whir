import SwiftUI

struct BehaviorSettings: View {
    @State private var opener = Preferences.fileOpener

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
        }
    }
}
