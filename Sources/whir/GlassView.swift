import AppKit

/// What is behind the sidebar and between the panes: frosted glass, with the
/// theme's colour over it thick enough to read on whatever is under the window.
/// In full screen there is nothing to see through to, so it is solid.
final class GlassView: NSView {
    private let frost = NSVisualEffectView()
    private let tint = NSView()

    var isSolid = false { didSet { if oldValue != isSolid { paint() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        frost.blendingMode = .behindWindow
        frost.material = .popover
        // The same whether or not Whir is in front: it is often beside
        // something else you are working in.
        frost.state = .active
        tint.wantsLayer = true
        for view in [frost, tint] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        paint()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        let theme = Theme.current
        frost.isHidden = isSolid
        tint.layer?.backgroundColor = theme.chrome.withAlphaComponent(isSolid ? 1 : theme.isDark ? 0.7 : 0.65).cgColor
        guard let window else { return }
        window.isOpaque = isSolid
        window.backgroundColor = isSolid ? theme.chrome : .clear
        window.invalidateShadow()
    }
}
