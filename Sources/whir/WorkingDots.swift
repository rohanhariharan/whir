import AppKit

/// Three dots that bounce and flash in turn while an agent works.
///
/// The motion belongs to the render server: nothing in the app wakes up to
/// draw it, however many agents are running.
final class WorkingDots: NSView {
    static let size = NSSize(width: 16, height: 12)

    private static let dot: CGFloat = 3.5
    private static let gap: CGFloat = 2.5
    private static let period: CFTimeInterval = 1.1

    private let dots = (0..<3).map { _ in CALayer() }

    var color: NSColor = .white {
        didSet { if oldValue != color { paint() } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for dot in dots {
            dot.cornerRadius = Self.dot / 2
            layer?.addSublayer(dot)
        }
        paint()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(animate),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Clicks belong to the row underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let span = Self.dot * 3 + Self.gap * 2
        for (index, dot) in dots.enumerated() {
            dot.frame = CGRect(
                x: (bounds.width - span) / 2 + CGFloat(index) * (Self.dot + Self.gap),
                // Resting low leaves the bounce centred on the row.
                y: (bounds.height - Self.dot) / 2 - 1.5,
                width: Self.dot, height: Self.dot
            )
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { animate() }
    }

    private func paint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for dot in dots { dot.backgroundColor = color.cgColor }
        CATransaction.commit()
    }

    @objc private func animate() {
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for (index, dot) in dots.enumerated() {
            dot.removeAllAnimations()
            dot.opacity = still ? 0.8 : 0.35
            guard !still else { continue }

            let times: [NSNumber] = [0, 0.22, 0.48, 1]
            let bounce = CAKeyframeAnimation(keyPath: "transform.translation.y")
            bounce.values = [0, 4, 0, 0]
            bounce.keyTimes = times
            let flash = CAKeyframeAnimation(keyPath: "opacity")
            flash.values = [0.35, 1, 0.35, 0.35]
            flash.keyTimes = times

            let group = CAAnimationGroup()
            for animation in [bounce, flash] {
                animation.timingFunctions = [.easeOut, .easeIn, .linear].map { CAMediaTimingFunction(name: $0) }
                animation.duration = Self.period
            }
            group.animations = [bounce, flash]
            group.duration = Self.period
            group.repeatCount = .infinity
            group.isRemovedOnCompletion = false
            // Each dot runs a step behind the one before it. Counting from a
            // shared clock keeps every working session in time with the others.
            group.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: Self.period)
                + Self.period - Double(index) * 0.16
            dot.add(group, forKey: "work")
        }
    }
}
