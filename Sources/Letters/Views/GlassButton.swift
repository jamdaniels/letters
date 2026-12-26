import Cocoa

/// An icon on Liquid Glass that floats over content, which scrolls behind it.
final class GlassButton: NSButton {
    static let height: CGFloat = 32
    /// Space to the edges of the window.
    static let margin: CGFloat = 12
    /// What scrolls below the button leaves this much space at its end.
    static let clearance: CGFloat = height + margin * 2

    /// Gets the scrolling over the button, which would otherwise be lost.
    var onScroll: ((NSEvent) -> Void)?

    init(symbolName: String, tooltip: String, width: CGFloat = height, target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        bezelStyle = .glass
        borderShape = width == Self.height ? .circle : .capsule
        imagePosition = .imageOnly
        contentTintColor = Palette.text
        self.target = target
        self.action = action
        setSymbol(symbolName, tooltip: tooltip)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: Self.height),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// `isAnimated`: the old icon quickly fades into the new one.
    func setSymbol(_ name: String, tooltip: String, isAnimated: Bool = false) {
        guard tooltip != toolTip else { return }
        if isAnimated {
            let transition = CATransition()
            transition.type = .fade
            transition.duration = 0.18
            layer?.add(transition, forKey: "symbol")
        }
        image = .symbol(name, pointSize: 13, weight: .medium, label: tooltip)
        toolTip = tooltip
    }

    override var mouseDownCanMoveWindow: Bool { false }

    /// A page below would show its own cursor. WebKit leaves it alone in cursor rects.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func scrollWheel(with event: NSEvent) {
        if let onScroll { onScroll(event) } else { super.scrollWheel(with: event) }
    }
}
