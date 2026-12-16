import SwiftUI

struct AgentSettings: View {
    @State private var allowsControl = Preferences.allowsControl
    @State private var guide = Guide.check()
    @State private var problem: String?

    private enum Guide {
        case missing, old, current

        static let file = Client.skillFile(in: Client.skillFolder)

        static func check() -> Guide {
            guard let saved = try? String(contentsOf: file, encoding: .utf8) else { return .missing }
            return saved == Client.guide ? .current : .old
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $allowsControl) {
                    SettingLabel(
                        title: "Let programs control Whir",
                        detail: "Agents can open, read and type into any pane, and use pages you are signed in to in Whir’s browser."
                    )
                }
                .onChange(of: allowsControl) { _, value in Preferences.allowsControl = value }
            }
            Section {
                LabeledContent {
                    switch guide {
                    case .missing: Button("Install") { install() }
                    case .old: Button("Update") { install() }
                    case .current:
                        Label("Installed", systemImage: "checkmark").foregroundStyle(.secondary)
                    }
                } label: {
                    SettingLabel(
                        title: "Guide for Claude Code and OpenCode",
                        detail: "Teaches them the whir command. Saved in ~/.claude/skills."
                    )
                }
            } footer: {
                Text("For any other agent, ask it to run `whir guide`.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { guide = .check() }
        .alert("The guide couldn’t be saved", isPresented: .constant(problem != nil)) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private func install() {
        do { try Client.installSkill(at: Guide.file) } catch { problem = error.localizedDescription }
        guide = .check()
    }
}
