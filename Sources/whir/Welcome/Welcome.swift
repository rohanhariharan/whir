import AppKit
import SwiftUI

/// What the first pane knows: which step it is on and how each agent is doing.
@MainActor
final class Welcome: ObservableObject {
    /// In the order they are gone through; `kernel` and `screen` only for
    /// someone who chose to set boxes up.
    enum Step: Int { case agents, boxes, kernel, screen, bookmarks }

    struct Row: Identifiable, Equatable {
        enum State: Equatable { case missing, new, under(Introduction.Progress), done }
        let agent: CodingAgent
        var state: State
        var id: String { agent.id }
    }

    @Published private(set) var step = Step.agents
    /// Which way the last move went, for the side the next step comes from.
    private(set) var isForward = true
    /// The graphical box being described.
    @Published var installer: URL?
    @Published var screenName = "linux"
    @Published var screenCPUs = min(6, ProcessInfo.processInfo.activeProcessorCount)
    @Published var screenMemory = min(8, Int(ProcessInfo.processInfo.physicalMemory >> 30) / 2)
    @Published var screenDisk = 64
    @Published private(set) var screenProblem: String?
    /// Opens the new one beside this page.
    var openScreen: ((String) throws -> Void)?
    /// Every agent Jet knows, those on this Mac first. Nil while still looking.
    @Published private(set) var rows: [Row]?
    @Published var bookmarks: [Bookmark] = []
    /// A command being typed.
    @Published var draft = ""

    /// Opens a pane for an agent, below the last one if there is one.
    var openPane: ((_ below: PanelView?) -> PanelView?)?
    var showPane: ((PanelView) -> Void)?
    var addBookmark: ((String) -> Void)?
    var removeBookmark: ((String) -> Void)?
    var finish: (() -> Void)?

    /// The one being set up, latest first.
    var chosen: CodingAgent? {
        let busy = (rows ?? []).filter { if case .under = $0.state { return true } else { return false } }
        return (busy.first { $0.id == latestAgent } ?? busy.last)?.agent
    }

    private var latestAgent: String?
    private var introductions: [String: Introduction] = [:]
    private weak var latest: PanelView?
    private var watch: Timer?

    /// Where programs are, as the shell has it.
    private var folders: [String] = []
    private var returning: NSObjectProtocol?

    init() {
        Task { [weak self] in
            await self?.lookAround()
            guard let self else { return }
            let states = CodingAgent.known.map { Row(agent: $0, state: self.state(of: $0)) }
            self.rows = states.filter { $0.state != .missing } + states.filter { $0.state == .missing }
        }
        // The agent writes the file itself, so the file is how we know. One that
        // gets installed while this is open turns up the same way.
        watch = .scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        // Installing one can put a new folder on the shell's path.
        returning = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { await self?.lookAround() }
        }
    }

    private func lookAround() async { folders = await CodingAgent.searchPath() }

    private func state(of agent: CodingAgent) -> Row.State {
        !agent.isInstalled(in: folders) ? .missing : agent.knowsWhir ? .done : .new
    }

    func stop() {
        watch?.invalidate()
        returning.map(NotificationCenter.default.removeObserver)
        introductions.values.forEach { $0.stop() }
        introductions = [:]
    }

    private func check() {
        for row in rows ?? [] {
            switch row.state {
            case .done: break
            case .missing: set(state(of: row.agent), for: row.id)
            case .new, .under:
                guard row.agent.knowsWhir else { break }
                introductions.removeValue(forKey: row.id)?.stop()
                set(.done, for: row.id)
            }
        }
    }

    private func set(_ state: Row.State, for id: String) {
        guard let index = rows?.firstIndex(where: { $0.id == id }), rows?[index].state != state else { return }
        rows?[index].state = state
    }

    // MARK: - What can be pressed

    func setUp(_ agent: CodingAgent) {
        if let panel = introductions[agent.id]?.panel { showPane?(panel); return }
        guard let panel = openPane?(latest) else { return }
        latest = panel
        latestAgent = agent.id
        let introduction = Introduction(agent, in: panel)
        introductions[agent.id] = introduction
        set(.under(introduction.progress), for: agent.id)
        introduction.onChange = { [weak self, weak introduction] in
            if let introduction { self?.set(.under(introduction.progress), for: agent.id) }
        }
        introduction.onEnd = { [weak self] in
            self?.introductions[agent.id] = nil
            self?.set(agent.knowsWhir ? .done : .new, for: agent.id)
        }
    }

    /// A prompt is waiting to be sent, so Return is meant for it.
    var isIntroducing: Bool { !introductions.isEmpty }

    private func go(_ to: Step) {
        isForward = to.rawValue > step.rawValue
        step = to
    }

    func next() {
        Preferences.isWelcomed = true
        switch step {
        case .agents: go(.boxes)
        case .boxes: go(.kernel)
        case .kernel: go(.screen)
        case .screen: createScreen()
        case .bookmarks: finish?()
        }
    }

    func skip() {
        Preferences.isWelcomed = true
        finish?()
    }

    /// Boxes can wait; on to what is left.
    func later() { go(.bookmarks) }

    func back() {
        switch step {
        case .agents: break
        case .boxes: go(.agents)
        case .kernel: go(.boxes)
        case .screen: go(.kernel)
        case .bookmarks: go(.boxes)
        }
    }

    /// Make it and start its installer. Without one there is nothing to make.
    private func createScreen() {
        guard let installer else { return }
        let name = screenName.trimmingCharacters(in: .whitespaces)
        do {
            try GBoxCommand.make(name, iso: installer.path, cpus: screenCPUs, memory: screenMemory * 1024, disk: screenDisk, folder: nil)
            try openScreen?(name)
            screenProblem = nil
            go(.bookmarks)
        } catch {
            screenProblem = (error as? CommandError)?.message ?? error.localizedDescription
        }
    }
}

/// The pane itself.
final class WelcomeView: NSView, PaneContent {
    let model: Welcome
    private let page: WelcomePage

    init() {
        model = Welcome()
        page = WelcomePage(rootView: WelcomeSteps(model: model))
        super.init(frame: .zero)
        // The pane decides the size, not what is on the page.
        page.sizingOptions = []
        page.translatesAutoresizingMaskIntoConstraints = false
        addSubview(page)
        NSLayoutConstraint.activate([
            page.leadingAnchor.constraint(equalTo: leadingAnchor), page.trailingAnchor.constraint(equalTo: trailingAnchor),
            page.topAnchor.constraint(equalTo: topAnchor), page.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        page.onFocus = { [weak self] in self?.onFocus?() }
        page.onReturn = { [weak self] in
            guard let self, !self.model.isIntroducing else { return false }
            self.model.next()
            return true
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var mouseDownCanMoveWindow: Bool { false }

    var onFocus: (() -> Void)?
    var onExit: (() -> Void)?
    var keyboardTarget: NSView { page }
    var workingDirectory: String? { nil }
    var title: String { "Welcome to Jet" }
    func shutDown() { model.stop() }
    func settle() {}

    var onSearch: ((Int?, Int) -> Void)?
    func look(for text: String) {}
    func selectMatch(older: Bool) {}
    func endSearch() {}
}

private final class WelcomePage: NSHostingView<WelcomeSteps> {
    var onFocus: (() -> Void)?
    var onReturn: (() -> Bool)?

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func becomeFirstResponder() -> Bool {
        onFocus?()
        return super.becomeFirstResponder()
    }

    override func mouseDown(with event: NSEvent) {
        onFocus?()
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if window?.firstResponder === self, event.keyCode == 36 || event.keyCode == 76, onReturn?() == true { return }
        super.keyDown(with: event)
    }
}
