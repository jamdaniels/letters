import Cocoa

/// A flat button filled like the tab track (new tab, settings, find bar), darker on hover: a circle for an icon,
/// a capsule for a title. A ghost button has no fill until hovered. State changes are instantaneous (zero animations).
final class FlatButton: NSButton {
    private static let titlePadding: CGFloat = 12

    private var isHovered = false
    var isGhost = false {
        didSet { needsDisplay = true }
    }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled { isHovered = false }
            needsDisplay = true
        }
    }

    /// Round icon button.
    init(symbolName: String, pointSize: CGFloat, tooltip: String, diameter: CGFloat, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        setup(height: diameter, tooltip: tooltip, target: target, action: action)
        imagePosition = .imageOnly
        image = .symbol(symbolName, pointSize: pointSize, weight: .medium, label: tooltip)
        widthAnchor.constraint(equalToConstant: diameter).isActive = true
    }

    /// Capsule text button.
    init(title: String, height: CGFloat, tooltip: String, target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        setup(height: height, tooltip: tooltip, target: target, action: action)
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium),
            .foregroundColor: Palette.text,
        ])
    }

    private func setup(height: CGFloat, tooltip: String, target: AnyObject?, action: Selector?) {
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        contentTintColor = Palette.textSecondary
        toolTip = tooltip
        self.target = target
        self.action = action
        wantsLayer = true
        layer?.cornerRadius = height / 2
        heightAnchor.constraint(equalToConstant: height).isActive = true
        // `.inVisibleRect` keeps the area in sync with the view, so it never needs replacing.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        if imagePosition != .imageOnly { size.width += FlatButton.titlePadding * 2 }
        return size
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    /// Borderless, so no bezel insets: the frame is exactly the circle or capsule.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func updateLayer() {
        super.updateLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let active = isEnabled && (isHovered || isHighlighted)
        if isGhost && !active {
            layer?.backgroundColor = nil
            return
        }
        let fill = active ? Palette.tabTrackHover : Palette.tabTrack
        layer?.backgroundColor = Palette.cgColor(fill, for: effectiveAppearance)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }
}
