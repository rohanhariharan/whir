import SwiftUI
import UniformTypeIdentifiers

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

    /// What the step is about: the agents, the two kinds of box, or Jet itself.
    @ViewBuilder
    private var picture: some View {
        ZStack(alignment: .leading) {
            if model.step == .agents, let rows = model.rows {
                AgentWheel(agents: rows.map(\.agent), chosen: model.chosen).transition(.opacity)
            } else if [.boxes, .kernel, .screen].contains(model.step) {
                BoxPictures(theme: theme).transition(.opacity)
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
            case .agents: AgentStep(model: model, theme: theme).transition(slide)
            case .boxes: BoxStep(theme: theme).transition(slide)
            case .kernel: KernelStep(theme: theme).transition(slide)
            case .screen: ScreenStep(model: model, theme: theme).transition(slide)
            case .bookmarks: BookmarkStep(model: model, theme: theme).transition(slide)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(still ? .easeOut(duration: 0.15) : .spring(duration: 0.45, bounce: 0.18), value: model.step)
    }

    private var buttons: some View {
        HStack {
            switch model.step {
            case .agents:
                quiet("Skip", model.skip)
                Spacer()
                main("Next", model.next)
            case .boxes:
                quiet("Back", model.back)
                Spacer()
                Button("Later") { model.later() }.buttonStyle(StepButton(theme: theme)).padding(.trailing, 6)
                main("Set Up Now", model.next)
            case .kernel:
                quiet("Back", model.back)
                Spacer()
                main("Continue", model.next)
            case .screen:
                quiet("Back", model.back)
                Spacer()
                Button("Later") { model.later() }.buttonStyle(StepButton(theme: theme)).padding(.trailing, 6)
                main("Create and Start", model.next)
                    .disabled(model.installer == nil)
                    .opacity(model.installer == nil ? 0.4 : 1)
            case .bookmarks:
                quiet("Back", model.back)
                Spacer()
                main("Start Using Jet", model.next)
            }
        }
    }

    private func quiet(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(StepButton(theme: theme))
    }

    private func main(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(StepButton(theme: theme, isMain: true))
    }

    /// Steps come from the side they live on, and leave the same way.
    private var slide: AnyTransition {
        still ? .opacity : .offset(x: model.isForward ? 44 : -44).combined(with: .opacity)
    }
}

// MARK: - Boxes

/// A box, and a box with a screen.
private struct BoxPictures: View {
    let theme: Theme

    var body: some View {
        HStack(spacing: 22) {
            cube
            ZStack(alignment: .bottomTrailing) {
                cube.padding(.trailing, 9).padding(.bottom, 5)
                Image(systemName: "display")
                    .font(.system(size: 22, weight: .regular))
                    .padding(2)
                    .background(Color(theme.pane), in: .rect(cornerRadius: 4))
            }
        }
        .foregroundStyle(Color(theme.ink))
        .accessibilityHidden(true)
    }

    private var cube: some View {
        Image(systemName: "cube").font(.system(size: 42, weight: .light))
    }
}

private struct BoxStep: View {
    let theme: Theme

    var body: some View {
        StepText(
            title: "Set up boxes and gboxes",
            detail: "A box is a small Linux computer for an agent, with one folder of yours inside. "
                + "A gbox is a whole Linux desktop in a pane, which an agent can see and use.",
            theme: theme
        )
    }
}

private struct KernelStep: View {
    let theme: Theme
    @StateObject private var model = BoxSettingsModel()
    @State private var cpus = Preferences.boxCPUs
    @State private var memory = Preferences.boxMemory

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepText(
                title: "Choose a kernel for boxes",
                detail: "New boxes start with it. One you don’t download now is fetched when the first box needs it.",
                theme: theme
            )
            if let reason = Boxes.unavailable {
                Text("Boxes can’t run on this Mac: \(reason).").font(.system(size: 12)).foregroundStyle(Color(theme.waiting))
            } else {
                Rows(theme: theme, items: model.rows) { row in kernel(row) }
                if let problem = model.problem {
                    Text(problem).font(.system(size: 11.5)).foregroundStyle(Color(theme.waiting)).padding(.top, 6)
                }
                HStack(spacing: 20) {
                    Choice(title: "Processors", value: $cpus, choices: [1, 2, 4, 6, 8].filter { $0 <= ProcessInfo.processInfo.activeProcessorCount }) { "\($0)" }
                    Choice(title: "Memory", value: $memory, choices: [1024, 2048, 4096, 8192].filter { $0 <= Int(ProcessInfo.processInfo.physicalMemory >> 20) / 2 }) { "\($0 / 1024) GB" }
                }
                .padding(.top, 14)
                .onChange(of: cpus) { _, value in Preferences.boxCPUs = value }
                .onChange(of: memory) { _, value in Preferences.boxMemory = value }
            }
        }
        .onAppear { model.load() }
    }

    private func kernel(_ row: BoxSettingsModel.KernelRow) -> some View {
        HStack(spacing: 11) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).font(.system(size: 13, weight: .medium)).foregroundStyle(Color(theme.ink))
                Text(row.note).font(.system(size: 11.5)).foregroundStyle(Color(theme.secondary)).lineLimit(2)
            }
            Spacer(minLength: 8)
            if let done = model.downloading[row.id] {
                ProgressView(value: done).frame(width: 70).padding(.trailing, 4)
            } else if model.chosen == row.id {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(theme.ink)).padding(.trailing, 8).accessibilityLabel("Chosen")
                if !row.isHere { Button("Download") { model.download(row.id) }.buttonStyle(RowButton(theme: theme)) }
            } else {
                Button("Use") { model.choose(row.id) }.buttonStyle(RowButton(theme: theme))
            }
        }
        .frame(minHeight: 50)
    }
}

private struct ScreenStep: View {
    @ObservedObject var model: Welcome
    let theme: Theme
    @State private var isChoosing = false

    /// The kind of installer this Mac can run.
    #if arch(arm64)
    private static let machine = "arm64"
    #else
    private static let machine = "amd64"
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepText(
                title: "Add a graphical box",
                detail: "Choose a Linux installer for \(Self.machine). It starts beside this page, and you install it as you would on any computer.",
                theme: theme
            )
            VStack(spacing: 0) {
                HStack(spacing: 11) {
                    Text(model.installer?.lastPathComponent ?? "No installer chosen")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(model.installer == nil ? theme.secondary : theme.ink))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button("Choose ISO…") { isChoosing = true }.buttonStyle(RowButton(theme: theme))
                }
                .frame(height: 46)
                HStack(spacing: 11) {
                    Text("Name").font(.system(size: 13)).foregroundStyle(Color(theme.secondary))
                    TextField("linux", text: $model.screenName)
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing)
                        .font(Font(Fonts.mono(size: 12.5)))
                }
                .padding(.trailing, 4)
                .frame(height: 40)
            }
            .padding(.leading, 13)
            .padding(.trailing, 9)
            .background(Color(theme.chrome), in: .rect(cornerRadius: 10))
            HStack(spacing: 16) {
                Choice(title: "Processors", value: $model.screenCPUs, choices: [2, 4, 6, 8, 12].filter { $0 <= ProcessInfo.processInfo.activeProcessorCount }) { "\($0)" }
                Choice(title: "Memory", value: $model.screenMemory, choices: [2, 4, 8, 16].filter { $0 <= Int(ProcessInfo.processInfo.physicalMemory >> 30) / 2 }) { "\($0) GB" }
                Choice(title: "Disk", value: $model.screenDisk, choices: [32, 64, 128, 256]) { "\($0) GB" }
            }
            .padding(.top, 14)
            Link("Get Debian for \(Self.machine)", destination: URL(string: "https://www.debian.org/distrib/netinst")!)
                .font(.system(size: 12))
                .padding(.top, 12)
            if let problem = model.screenProblem {
                Text(problem).font(.system(size: 11.5)).foregroundStyle(Color(theme.waiting)).padding(.top, 8)
            }
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [UTType(filenameExtension: "iso") ?? .data]) { result in
            if case let .success(url) = result { model.installer = url }
        }
    }
}

/// A named menu of a few values.
private struct Choice: View {
    let title: String
    @Binding var value: Int
    let choices: [Int]
    let label: (Int) -> String

    var body: some View {
        Picker(title, selection: $value) {
            ForEach(choices, id: \.self) { Text(label($0)).tag($0) }
        }
        .font(.system(size: 12))
        .fixedSize()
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
                    + "Jet types the request, and you press Return to send it.",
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
