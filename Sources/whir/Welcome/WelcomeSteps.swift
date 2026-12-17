import SwiftUI

struct WelcomeSteps: View {
    @ObservedObject var model: Welcome
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still

    private var theme: Theme { Theme(isDark: scheme == .dark) }

    var body: some View {
        // With little room the words scroll, and the buttons stay in reach.
        ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 24) {
                picture.padding(.bottom, -6)
                steps
                buttons
            }
            .frame(maxWidth: 400)
            .padding(.vertical, 24)
            VStack(spacing: 0) {
                ScrollView { steps.frame(maxWidth: 400).padding(.vertical, 16).frame(maxWidth: .infinity) }
                    .scrollBounceBehavior(.basedOnSize)
                buttons.frame(maxWidth: 400).padding(.vertical, 12)
            }
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(theme.pane))
        .tint(Color(theme.cursor))
    }

    /// The agents while they are the subject, and Whir itself otherwise.
    @ViewBuilder
    private var picture: some View {
        ZStack(alignment: .leading) {
            if model.step == .agents, let rows = model.rows {
                AgentWheel(agents: rows.map(\.agent), chosen: model.chosen).transition(.opacity)
            } else if let icon = AppIcon.current.picture, model.rows != nil {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 52, height: 52)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: AgentWheel.height)
        .animation(.easeOut(duration: 0.25), value: model.step)
    }

    private var steps: some View {
        ZStack(alignment: .topLeading) {
            switch model.step {
            case .agents: AgentStep(model: model, theme: theme).transition(slide(from: -1))
            case .bookmarks: BookmarkStep(model: model, theme: theme).transition(slide(from: 1))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(still ? .easeOut(duration: 0.15) : .spring(duration: 0.45, bounce: 0.18), value: model.step)
    }

    private var buttons: some View {
        HStack {
            Button(model.step == .agents ? "Skip" : "Back") { if model.step == .agents { model.skip() } else { model.back() } }
                .buttonStyle(StepButton(theme: theme))
            Spacer()
            Button(model.step == .agents ? "Next" : "Start Using Whir") { model.next() }
                .buttonStyle(StepButton(theme: theme, isMain: true))
        }
    }

    /// Steps come from the side they live on, and leave the same way.
    private func slide(from side: CGFloat) -> AnyTransition {
        still ? .opacity : .offset(x: side * 44).combined(with: .opacity)
    }
}

private struct StepText: View {
    let title: String
    let detail: String
    let theme: Theme

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Color(theme.ink))
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.system(size: 13))
                .lineSpacing(2.5)
                .foregroundStyle(Color(theme.secondary))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 20)
    }
}

// MARK: - Agents

private struct AgentStep: View {
    @ObservedObject var model: Welcome
    let theme: Theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepText(
                title: "Set up your agents",
                detail: "Teach them to open panes, run things in the background and read what happens. "
                    + "Whir types the request, and you press Return to send it.",
                theme: theme
            )
            if let rows = model.rows {
                Rows(theme: theme, items: rows) { AgentRow(row: $0, theme: theme, setUp: model.setUp) }
            }
        }
    }
}

private struct AgentRow: View {
    let row: Welcome.Row
    let theme: Theme
    let setUp: (CodingAgent) -> Void

    private var detail: String {
        switch row.state {
        case .missing: return ""
        case .new, .done: return row.agent.shownFile
        case .under(.opening): return "Opening"
        case .under(.asking): return "Answer its question first"
        case .under(.ready): return "Press Return in its pane"
        case .under(.working): return "Writing the note"
        }
    }

    private var isYourTurn: Bool { row.state == .under(.asking) || row.state == .under(.ready) }

    var body: some View {
        HStack(spacing: 11) {
            // In colour above, grey here if there is nothing to set up.
            AgentLogo(agent: row.agent, size: 26, isGrey: row.state == .missing)
                .opacity(row.state == .missing ? 0.5 : 1)
                .padding(.leading, -3)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.agent.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(row.state == .missing ? theme.tertiary : theme.ink))
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(isYourTurn ? theme.waiting : theme.secondary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            switch row.state {
            case .missing:
                Text("Not installed").font(.system(size: 11.5)).foregroundStyle(Color(theme.tertiary)).padding(.trailing, 8)
            case .new: Button("Set Up") { setUp(row.agent) }.buttonStyle(RowButton(theme: theme))
                    .accessibilityLabel("Set up \(row.agent.name)")
            case .under: Fan(face: isYourTurn ? .waiting : .running).padding(.trailing, 8)
            case .done: Fan(face: .done).padding(.trailing, 8).accessibilityElement().accessibilityLabel("Set up")
            }
        }
        .frame(height: row.state == .missing ? 38 : 50)
        .contentShape(.rect)
        .onTapGesture { if case .under = row.state { setUp(row.agent) } }
    }
}

private struct Fan: NSViewRepresentable {
    let face: PixelWhir.Face

    func makeNSView(context: Context) -> PixelWhir {
        let fan = PixelWhir(frame: .zero)
        fan.face = face
        return fan
    }
    func updateNSView(_ fan: PixelWhir, context: Context) { fan.face = face }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PixelWhir, context: Context) -> CGSize? {
        CGSize(width: PixelWhir.size, height: PixelWhir.size)
    }
}

// MARK: - Bookmarks

private struct BookmarkStep: View {
    @ObservedObject var model: Welcome
    let theme: Theme

    private struct Item: Identifiable {
        let command: String
        let isSaved: Bool
        var id: String { command }
    }

    /// The agents on this Mac, then whatever else has been saved.
    private var items: [Item] {
        let saved = model.bookmarks.map(\.command)
        var seen = Set<String>()
        return ((model.rows ?? []).filter { $0.state != .missing }.map(\.agent.command) + saved)
            .filter { seen.insert($0).inserted }
            .map { Item(command: $0, isSaved: saved.contains($0)) }
    }

    private var typed: String { model.draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepText(
                title: "Save the commands you run most",
                detail: "They become buttons at the top of the sidebar. Press one to run it.", theme: theme
            )
            if !items.isEmpty {
                Rows(theme: theme, items: items) { item in
                    HStack(spacing: 11) {
                        ProgramPicture(program: item.command.split(separator: " ").first.map(String.init) ?? "", theme: theme)
                        Text(item.command)
                            .font(Font(Fonts.mono(size: 12.5)))
                            .foregroundStyle(Color(theme.ink))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 8)
                        Button(item.isSaved ? "Remove" : "Save") {
                            if item.isSaved { model.removeBookmark?(item.command) } else { model.addBookmark?(item.command) }
                        }
                        .buttonStyle(RowButton(theme: theme, isQuiet: item.isSaved))
                        .accessibilityLabel("\(item.isSaved ? "Remove" : "Save") \(item.command)")
                    }
                    .frame(height: 50)
                }
                .padding(.bottom, 10)
            }
            HStack(spacing: 8) {
                TextField("Another command", text: $model.draft)
                    .textFieldStyle(.plain)
                    .font(Font(Fonts.mono(size: 12.5)))
                    .onSubmit(save)
                Button("Save", action: save)
                    .buttonStyle(RowButton(theme: theme))
                    .opacity(typed.isEmpty ? 0 : 1)
                    .disabled(typed.isEmpty)
            }
            .padding(.leading, 13)
            .padding(.trailing, 9)
            .frame(height: 42)
            .background(Color(theme.chrome), in: .rect(cornerRadius: 10))
        }
    }

    private func save() {
        guard !typed.isEmpty else { return }
        if !model.bookmarks.contains(where: { $0.command == typed }) { model.addBookmark?(typed) }
        model.draft = ""
    }
}

// MARK: - Shared parts

/// Rows on one surface, a step away from the pane as everything else is.
private struct Rows<Item: Identifiable, Content: View>: View {
    let theme: Theme
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                content(item)
                    .padding(.leading, 13)
                    .padding(.trailing, 9)
            }
        }
        .background(Color(theme.chrome), in: .rect(cornerRadius: 10))
    }
}

private struct ProgramPicture: View {
    let program: String
    let theme: Theme

    var body: some View {
        if let image = ProgramIcon.image(for: program, size: 18, color: theme.secondary) {
            Image(nsImage: image).resizable().scaledToFit().frame(width: 20, height: 20).accessibilityHidden(true)
        }
    }
}

private struct StepButton: ButtonStyle {
    let theme: Theme
    var isMain = false

    func makeBody(configuration: Configuration) -> some View {
        Pressable(isPressed: configuration.isPressed) { hovered in
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(isMain ? theme.pane : hovered ? theme.ink : theme.secondary))
                .padding(.horizontal, 15)
                .frame(height: 32)
                .background(Color(isMain ? theme.ink : hovered ? theme.hover : .clear), in: .rect(cornerRadius: 8))
                .padding(.leading, isMain ? 0 : -15)
        }
    }
}

private struct RowButton: ButtonStyle {
    let theme: Theme
    var isQuiet = false

    func makeBody(configuration: Configuration) -> some View {
        Pressable(isPressed: configuration.isPressed) { hovered in
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(isQuiet && !hovered ? theme.secondary : theme.ink))
                .padding(.horizontal, 11)
                .frame(height: 26)
                .background(Color(isQuiet && !hovered ? .clear : theme.selected), in: .rect(cornerRadius: 7))
        }
    }
}

private struct Pressable<Content: View>: View {
    let isPressed: Bool
    @ViewBuilder let content: (Bool) -> Content
    @State private var isHovered = false

    var body: some View {
        content(isHovered)
            .contentShape(.rect)
            .scaleEffect(isPressed ? 0.96 : 1)
            .animation(.spring(duration: 0.2), value: isPressed)
            .onHover { isHovered = $0 }
    }
}
