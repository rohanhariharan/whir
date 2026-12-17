import Foundation

/// Opens an agent and puts the request in its prompt, for you to send.
///
/// Agents like to ask something first: whether you trust the folder, or whether
/// you want some new feature. Those questions ignore pasted text, so the request
/// is pasted once the screen is still, looked for, and pasted again after the
/// screen has moved on. It is never sent from here.
@MainActor
final class Introduction {
    enum Progress: Equatable { case opening, asking, ready, working }

    let agent: CodingAgent
    private(set) weak var panel: PanelView?
    private(set) var progress = Progress.opening { didSet { if oldValue != progress { onChange?() } } }
    var onChange: (() -> Void)?
    /// The agent was closed, or never started.
    var onEnd: (() -> Void)?

    private var task: Task<Void, Never>?

    init(_ agent: CodingAgent, in panel: PanelView) {
        self.agent = agent
        self.panel = panel
        panel.terminal?.run(agent.command)
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, !Task.isCancelled else { return }
                self.look()
            }
        }
    }

    func stop() { task?.cancel() }

    private let began = Date()
    private var hasStarted = false
    /// The screen as it was last time, and as it was when a paste went nowhere.
    private var last = "", refused: String?
    private var pasted: Date?

    private func look() {
        guard let panel, panel.window != nil, let terminal = panel.terminal, !terminal.session.isOver else { return end() }
        guard terminal.isReady, terminal.pending.isEmpty else { return }
        let program = terminal.session.foregroundProgram()
        let screen = terminal.text(lines: terminal.ghostty?.rows)
        defer { last = screen }

        guard program != nil else {
            // Back at the shell, where the request would be nonsense.
            if hasStarted || Date().timeIntervalSince(began) > 8 { end() }
            return
        }
        // One look at a shell's own startup must not pass for the agent.
        guard hasStarted else { hasStarted = last == screen && !screen.isEmpty; return }

        if progress == .ready || progress == .working {
            progress = terminal.activity?.state == .working ? .working : .ready
            return
        }
        if screen.contains(CodingAgent.opening) { progress = .ready; return }
        if let pasted {
            guard Date().timeIntervalSince(pasted) > 1 else { return }
            self.pasted = nil
            refused = screen
            progress = .asking
            return
        }
        guard screen == last, screen != refused else { return }
        pasted = Date()
        terminal.send(text: agent.request)
    }

    private func end() {
        stop()
        onEnd?()
    }
}
