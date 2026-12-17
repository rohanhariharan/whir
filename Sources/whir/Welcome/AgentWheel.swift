import SwiftUI

/// Every agent on a wheel seen from the front, which rolls sideways one icon at
/// a time. It stops at the one being set up.
struct AgentWheel: View {
    static let height: CGFloat = 68

    let agents: [CodingAgent]
    /// Where to stay, if somebody is busy with one.
    let chosen: CodingAgent?

    /// How far it has rolled. Places go on for ever and the agents repeat.
    @State private var position = 0
    @Environment(\.accessibilityReduceMotion) private var still

    /// What each stay depends on: a change starts the wait again.
    private struct Stay: Equatable { let chosen: CodingAgent?, still: Bool, count: Int }

    var body: some View {
        ZStack {
            // Enough to fill the front, and one coming round on each side.
            ForEach(position - 4...position + 4, id: \.self) { place in
                AgentLogo(agent: agent(at: place), size: 70)
                    .modifier(OnWheel(place: Double(place), position: Double(position)))
                    .transition(.identity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .accessibilityHidden(true)
        .task(id: Stay(chosen: chosen, still: still, count: agents.count)) { await roll() }
    }

    private func agent(at place: Int) -> CodingAgent {
        agents[((place % agents.count) + agents.count) % agents.count]
    }

    private func roll() async {
        guard agents.count > 1 else { return }
        if let chosen {
            let steps = (0..<agents.count).first { agent(at: position + $0) == chosen } ?? 0
            return turn(by: steps)
        }
        while !still {
            try? await Task.sleep(for: .seconds(1.7))
            guard !Task.isCancelled else { return }
            // Nothing to show to nobody.
            if NSApp.occlusionState.contains(.visible) { turn(by: 1) }
        }
    }

    private func turn(by steps: Int) {
        guard steps != 0 else { return }
        withAnimation(still ? nil : .spring(duration: 0.75, bounce: 0.28)) { position += steps }
    }
}

struct AgentLogo: View {
    let agent: CodingAgent
    let size: CGFloat
    var isGrey = false

    var body: some View {
        if let logo = isGrey ? ProgramIcon.greyLogo(of: agent.command) : ProgramIcon.logo(of: agent.command) {
            Image(nsImage: logo).resizable().interpolation(.high).frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}

/// Where a place on the rim is seen from the front: further round it is nearer
/// the edge, narrower, smaller and fainter.
private struct OnWheel: ViewModifier, Animatable {
    let place: Double
    var position: Double

    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    func body(content: Content) -> some View {
        let turn = (place - position) * 0.52
        let front = max(0, cos(min(max(turn, -.pi / 2), .pi / 2)))
        let depth = 0.55 + 0.45 * front
        content
            .scaleEffect(x: depth * (0.35 + 0.65 * front), y: depth)
            .opacity(abs(turn) >= .pi / 2 ? 0 : pow(front, 2.2))
            .offset(x: sin(min(max(turn, -.pi / 2), .pi / 2)) * 150)
            .zIndex(front)
    }
}
