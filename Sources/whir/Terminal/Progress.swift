#if canImport(AppKit)
import AppKit
import QuartzCore
#else
import Foundation
#endif

/// How far along a program says it is (OSC 9;4).
struct TerminalProgress: Equatable {
    enum Kind { case running, failed, paused }

    var kind: Kind
    /// From 0 to 1, or nil when it can't say.
    var fraction: Double?
}

#if canImport(AppKit)
/// A thin line along the top of a pane: filled as far as the program is, or
/// sliding back and forth while it can't say. Red once it failed, grey while
/// it is paused.
final class ProgressLine: CALayer {
    private let fill = CALayer()
    private var shown: (TerminalProgress, CGFloat, NSColor)?

    override init() {
        super.init()
        cornerRadius = 1.5
        masksToBounds = true
        fill.cornerRadius = 1.5
        addSublayer(fill)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ progress: TerminalProgress?, width: CGFloat, theme: Theme) {
        guard let progress else {
            shown = nil
            fill.removeAllAnimations()
            if !isHidden { isHidden = true }
            return
        }
        let colour = switch progress.kind {
        case .running: theme.cursor
        case .failed: theme.failed
        case .paused: theme.tertiary
        }
        // Drawn again with every frame, and a slide must not start over.
        if let shown, shown == (progress, width, colour) { return }
        shown = (progress, width, colour)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        isHidden = false
        frame = CGRect(x: 10, y: 1, width: max(0, width - 20), height: 3)
        backgroundColor = colour.withAlphaComponent(0.18).cgColor
        fill.backgroundColor = colour.cgColor
        fill.removeAllAnimations()

        // A failure with no number fills the line; anything else unknown slides,
        // unless motion is unwelcome.
        let slides = progress.fraction == nil && progress.kind == .running
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let part = CGFloat(progress.fraction ?? (slides ? 0.3 : 1))
        fill.opacity = progress.fraction == nil && progress.kind == .running && !slides ? 0.55 : 1
        fill.frame = CGRect(x: 0, y: 0, width: bounds.width * part, height: bounds.height)
        guard slides else { return }
        let slide = CABasicAnimation(keyPath: "position.x")
        slide.fromValue = fill.bounds.width / 2
        slide.toValue = bounds.width - fill.bounds.width / 2
        slide.duration = 1.1
        slide.autoreverses = true
        slide.repeatCount = .infinity
        slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        fill.add(slide, forKey: "slide")
    }
}
#endif
