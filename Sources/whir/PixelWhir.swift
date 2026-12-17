import AppKit

/// A five by five pixel fan. Two blades chase each other around while something
/// runs; when it ends the pixels settle into a tick or a cross, and an agent
/// that needs an answer turns them into an exclamation mark.
///
/// As with WorkingDots the motion belongs to the render server, so nothing in
/// the app wakes up to draw it.
final class PixelWhir: NSView {
    enum Face: Equatable { case running, done, failed, waiting }

    private static let pixel: CGFloat = 2.5, gap: CGFloat = 0.5, period: CFTimeInterval = 1.3
    static let size = pixel * 5 + gap * 4

    /// Clockwise from the top, with the corners left off so it reads as round.
    private static let ring = [(1, 0), (2, 0), (3, 0), (4, 1), (4, 2), (4, 3), (3, 4), (2, 4), (1, 4), (0, 3), (0, 2), (0, 1)]
    private static let tick = [(0, 2), (1, 3), (2, 2), (3, 1), (4, 0)]
    private static let cross = [(0, 0), (1, 1), (2, 2), (3, 3), (4, 4), (4, 0), (3, 1), (1, 3), (0, 4)]
    private static let bang = [(2, 0), (2, 1), (2, 2), (2, 4)]

    private let pixels = (0..<25).map { _ in CALayer() }

    var face = Face.running { didSet { if oldValue != face { show() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for pixel in pixels {
            pixel.opacity = 0
            layer?.addSublayer(pixel)
        }
        show()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(show), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    /// Clicks belong to the row underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let step = Self.pixel + Self.gap
        for (index, pixel) in pixels.enumerated() {
            pixel.frame = CGRect(x: CGFloat(index % 5) * step, y: CGFloat(index / 5) * step, width: Self.pixel, height: Self.pixel)
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { show() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        show()
    }

    @objc private func show() {
        let theme = Theme.current, still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        func lit(_ cells: [(Int, Int)]) -> Set<Int> { Set(cells.map { $0.1 * 5 + $0.0 }) }
        let color: NSColor, shape: Set<Int>
        switch face {
        case .running: (color, shape) = (theme.ink, [])
        case .done: (color, shape) = (theme.finished, lit(Self.tick))
        case .failed: (color, shape) = (theme.failed, lit(Self.cross))
        case .waiting: (color, shape) = (theme.waiting, lit(Self.bang))
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(still ? 0 : 0.3)
        for (index, pixel) in pixels.enumerated() {
            pixel.removeAnimation(forKey: "whir")
            pixel.backgroundColor = color.cgColor
            pixel.opacity = shape.contains(index) ? 1 : 0
        }
        CATransaction.commit()

        if face == .running {
            for (place, cell) in Self.ring.enumerated() {
                let pixel = pixels[cell.1 * 5 + cell.0]
                pixel.opacity = still ? 0.7 : 0.14
                if !still { pixel.add(Self.blade(place), forKey: "whir") }
            }
        } else if face == .waiting, !still {
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 1
            breathe.toValue = 0.45
            breathe.duration = 0.7
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.isRemovedOnCompletion = false
            for index in shape { pixels[index].add(breathe, forKey: "whir") }
        }
    }

    /// Bright as a blade goes by, then fading behind it, twice a turn.
    private static func blade(_ place: Int) -> CAAnimation {
        let fan = CAKeyframeAnimation(keyPath: "opacity")
        fan.values = [0.14, 1, 0.6, 0.32, 0.14, 0.14]
        fan.keyTimes = [0, 0.1, 0.32, 0.55, 0.8, 1]
        fan.duration = period / 2
        fan.repeatCount = .infinity
        fan.isRemovedOnCompletion = false
        // Counted from a shared clock, so every fan turns together.
        let turn = period / 2
        fan.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: turn) + turn - Double(place % 6) / 6 * turn
        return fan
    }
}
