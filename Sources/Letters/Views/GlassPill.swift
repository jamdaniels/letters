import Cocoa

/// Several controls side by side on one piece of glass, as high as a `GlassButton`.
class GlassPill: NSGlassEffectView {
    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        cornerRadius = GlassButton.height / 2
        heightAnchor.constraint(equalToConstant: GlassButton.height).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setViews(_ views: [NSView], spacing: CGFloat, inset: CGFloat) {
        let stack = NSStackView(views: views)
        stack.spacing = spacing
        stack.edgeInsets = NSEdgeInsets(top: 0, left: inset, bottom: 0, right: inset)
        contentView = stack
    }

    override var mouseDownCanMoveWindow: Bool { false }

    /// Otherwise the one of the image or page below would stay.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}
