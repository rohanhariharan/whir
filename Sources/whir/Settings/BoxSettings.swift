import SwiftUI
import UniformTypeIdentifiers

/// Boxes: how long they live, how big new ones are, the kernel they start with,
/// whose sign-ins they share, and the ones there are.
struct BoxSettings: View {
    @StateObject private var model = BoxSettingsModel()
    @State private var idle = Preferences.boxIdleMinutes
    @State private var stopsOnQuit = Preferences.stopsBoxesOnQuit
    @State private var startsForPanes = Preferences.startsBoxesForPanes
    @State private var cpus = Preferences.boxCPUs
    @State private var memory = Preferences.boxMemory
    @State private var signIns = Set(Preferences.boxSignIns)
    @State private var addingKernel = false

    private static let cores = ProcessInfo.processInfo.activeProcessorCount
    private static let most = Int(ProcessInfo.processInfo.physicalMemory >> 30) / 2

    var body: some View {
        Form {
            if let reason = Boxes.unavailable {
                Section {
                    SettingLabel(title: "Boxes can’t run on this Mac", detail: reason.prefix(1).uppercased() + reason.dropFirst() + ".")
                }
            }
            Section {
                Picker(selection: $idle) {
                    Text("Never").tag(0)
                    Text("After 5 minutes").tag(5)
                    Text("After 15 minutes").tag(15)
                    Text("After 30 minutes").tag(30)
                    Text("After an hour").tag(60)
                } label: {
                    SettingLabel(
                        title: "Stop idle boxes",
                        detail: "A box with no pane and no ssh into it stops, which frees its memory. Its disk stays, so it starts again as you left it."
                    )
                }
                .onChange(of: idle) { _, value in Preferences.boxIdleMinutes = value }
                Picker(selection: $stopsOnQuit) {
                    Text("Keep boxes running").tag(false)
                    Text("Stop them").tag(true)
                } label: {
                    SettingLabel(
                        title: "When you quit",
                        detail: "Boxes you keep carry on without a window, as your terminals can. Restarting your Mac stops them either way."
                    )
                }
                .onChange(of: stopsOnQuit) { _, value in Preferences.stopsBoxesOnQuit = value }
                Toggle(isOn: $startsForPanes) {
                    SettingLabel(
                        title: "Start boxes for their panes",
                        detail: "A pane on a box that has stopped, after a restart or when it was idle, starts it again when it connects."
                    )
                }
                .onChange(of: startsForPanes) { _, value in Preferences.startsBoxesForPanes = value }
            }

            Section("New boxes") {
                Picker(selection: $cpus) {
                    ForEach([1, 2, 4, 6, 8, 12, 16].filter { $0 <= Self.cores }, id: \.self) { Text("\($0)").tag($0) }
                } label: {
                    SettingLabel(title: "Processors", detail: "Shared with your Mac, not taken from it.")
                }
                .onChange(of: cpus) { _, value in Preferences.boxCPUs = value }
                Picker(selection: $memory) {
                    ForEach([1, 2, 4, 8, 16].filter { $0 <= Self.most }, id: \.self) { Text("\($0) GB").tag($0 * 1024) }
                } label: {
                    SettingLabel(title: "Memory", detail: "The most it can use. An idle box uses about 100 MB, plus a little more for each GB it may have.")
                }
                .onChange(of: memory) { _, value in Preferences.boxMemory = value }
            }

            Section("Kernel") {
                ForEach(model.rows) { row in
                    KernelRow(row: row, isChosen: model.chosen == row.id, model: model)
                }
                HStack {
                    Spacer()
                    Button("Add a Kernel File…") { addingKernel = true }
                }
                if let problem = model.problem {
                    Text(problem).font(.system(size: 11)).foregroundStyle(.red)
                }
            }
            .fileImporter(isPresented: $addingKernel, allowedContentTypes: [.data]) { result in
                if case let .success(url) = result { model.add(url) }
            }

            Section {
                ForEach(Boxes.signIns, id: \.id) { agent in
                    Toggle(isOn: Binding(
                        get: { signIns.contains(agent.id) },
                        set: { on in
                            if on { signIns.insert(agent.id) } else { signIns.remove(agent.id) }
                            Preferences.boxSignIns = Boxes.signIns.map(\.id).filter(signIns.contains)
                        }
                    )) {
                        Text(agent.name)
                    }
                }
            } header: {
                SettingLabel(
                    title: "Sign-ins every box shares",
                    detail: "Sign in once, in any box, and the others are signed in too. They are the boxes’ own: nothing from your Mac is shared, and your Mac keeps Claude Code’s sign-in where Linux can’t read it. Boxes that are running get a change when they next start."
                )
            }

            if !model.boxes.isEmpty {
                Section("Boxes") {
                    ForEach(model.boxes) { box in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(box.id)
                                Text(box.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove…") { model.confirmRemoving = box.id }
                        }
                    }
                }
            }
        }
        .onAppear { model.load() }
        .alert("Remove box \(model.confirmRemoving ?? "")?", isPresented: Binding(get: { model.confirmRemoving != nil }, set: { if !$0 { model.confirmRemoving = nil } })) {
            Button("Cancel", role: .cancel) { model.confirmRemoving = nil }
            Button("Remove", role: .destructive) { model.remove() }
        } message: {
            Text("It stops, and its disk is thrown away, with anything installed in it. Its folder on your Mac stays as it is.")
        }
    }
}

private struct KernelRow: View {
    let row: BoxSettingsModel.KernelRow
    let isChosen: Bool
    @ObservedObject var model: BoxSettingsModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isChosen ? Color.accentColor : .secondary)
                .onTapGesture { if row.isHere { model.choose(row.id) } }
                .accessibilityLabel(isChosen ? "For new boxes" : "Use for new boxes")
            VStack(alignment: .leading, spacing: 2) {
                Text("\(row.name)  ").font(.system(size: 13)) + Text(row.linux).font(.system(size: 11)).foregroundColor(.secondary)
                Text(row.note).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let done = model.downloading[row.id] {
                ProgressView(value: done).frame(width: 90)
            } else if !row.isHere {
                Button("Download") { model.download(row.id) }
            } else if !isChosen {
                Button("Use") { model.choose(row.id) }
                if row.canRemove { Button("Remove") { model.removeKernel(row.id) } }
            }
        }
    }
}

@MainActor
final class BoxSettingsModel: ObservableObject {
    struct KernelRow: Identifiable {
        var id: String
        var name: String
        var linux: String
        var note: String
        var isHere: Bool
        var canRemove: Bool
    }

    struct BoxRow: Identifiable {
        var id: String
        var detail: String
    }

    @Published var rows: [KernelRow] = []
    @Published var chosen = Kernels.chosen
    @Published var downloading: [String: Double] = [:]
    @Published var problem: String?
    @Published var boxes: [BoxRow] = []
    @Published var confirmRemoving: String?

    func load() {
        let installed = Kernels.installed()
        var rows = Kernels.known.map { known in
            KernelRow(id: known.id, name: known.name, linux: "Linux \(known.linux)", note: known.note,
                      isHere: installed.contains { $0.id == known.id }, canRemove: true)
        }
        for own in installed where !own.isKnown {
            rows.append(KernelRow(id: own.id, name: own.name, linux: "", note: "Your own", isHere: true, canRemove: true))
        }
        self.rows = rows
        chosen = Kernels.chosen
        let running = Set(Boxes.running().map(\.name))
        DispatchQueue.global(qos: .utility).async {
            let found = Boxes.all().map { name -> BoxRow in
                let disk = Boxes.diskUse(of: name)
                let folder = (Boxes.sharedFolder(of: name).map { ($0 as NSString).abbreviatingWithTildeInPath }) ?? ""
                let kernel = Kernels.known.first { $0.id == Boxes.kernel(of: name) }?.name ?? Boxes.kernel(of: name)
                let size = ByteCountFormatter.string(fromByteCount: Int64(disk), countStyle: .file)
                return BoxRow(id: name, detail: [folder, running.contains(name) ? "running" : "stopped", "\(size) on disk", kernel].joined(separator: " · "))
            }
            DispatchQueue.main.async { self.boxes = found }
        }
    }

    func choose(_ id: String) {
        Preferences.boxKernel = id
        chosen = id
    }

    func download(_ id: String) {
        guard let known = Kernels.known.first(where: { $0.id == id }) else { return }
        problem = nil
        downloading[id] = 0
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Kernels.download(known) { done in DispatchQueue.main.async { self.downloading[id] = done } } }
            DispatchQueue.main.async {
                self.downloading[id] = nil
                if case let .failure(error) = result { self.problem = (error as? CommandError)?.message ?? error.localizedDescription }
                self.load()
            }
        }
    }

    func add(_ url: URL) {
        problem = nil
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do { _ = try Kernels.add(url) } catch { problem = (error as? CommandError)?.message ?? error.localizedDescription }
        load()
    }

    func removeKernel(_ id: String) {
        problem = nil
        do { try Kernels.remove(id) } catch { problem = (error as? CommandError)?.message ?? error.localizedDescription }
        if Preferences.boxKernel == id { Preferences.boxKernel = nil }
        load()
    }

    func remove() {
        guard let name = confirmRemoving else { return }
        confirmRemoving = nil
        DispatchQueue.global(qos: .userInitiated).async {
            try? Boxes.remove(name)
            DispatchQueue.main.async { self.load() }
        }
    }
}
