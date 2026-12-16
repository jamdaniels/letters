import Cocoa

/// Minimal flat button with crisp 2 pt corners, subtle hover state, zero animations, and no tooltips.
final class CrispButton: NSButton {
    private var isHovered = false
    private var titleFont: NSFont?
    var showsBorder = false {
        didSet { needsDisplay = true }
    }

    init(
        symbolName: String,
        pointSize: CGFloat,
        weight: NSFont.Weight = .medium,
        accessibilityLabel: String,
        size: NSSize,
        target: AnyObject?,
        action: Selector?
    ) {
        super.init(frame: .zero)
        configure(target: target, action: action)
        imagePosition = .imageOnly
        image = .symbol(symbolName, pointSize: pointSize, weight: weight, label: accessibilityLabel)
        setAccessibilityLabel(accessibilityLabel)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size.width),
            heightAnchor.constraint(equalToConstant: size.height),
        ])
    }

    init(
        title: String,
        font: NSFont = .monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        accessibilityLabel: String,
        size: NSSize,
        target: AnyObject?,
        action: Selector?
    ) {
        self.titleFont = font
        super.init(frame: .zero)
        configure(target: target, action: action)
        self.font = font
        setStyledTitle(title)
        setAccessibilityLabel(accessibilityLabel)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size.width),
            heightAnchor.constraint(equalToConstant: size.height),
        ])
    }

    func setStyledTitle(_ title: String) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: titleFont ?? NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: Palette.text,
                .paragraphStyle: paragraph,
            ]
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func configure(target: AnyObject?, action: Selector?) {
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        focusRingType = .none
        contentTintColor = Palette.textSecondary
        self.target = target
        self.action = action
        wantsLayer = true
        layer?.cornerRadius = 2
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override var isEnabled: Bool {
        didSet {
            if !isEnabled { isHovered = false }
            needsDisplay = true
        }
    }

    override func updateLayer() {
        super.updateLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        alphaValue = isEnabled ? 1.0 : 0.4
        let fill: NSColor?
        if isEnabled && isHighlighted {
            fill = Palette.pressedFill
        } else if isEnabled && isHovered {
            fill = Palette.hoverFill
        } else {
            fill = nil
        }
        layer?.backgroundColor = fill.map { Palette.cgColor($0, for: effectiveAppearance) }
        layer?.borderWidth = showsBorder ? 1 : 0
        layer?.borderColor = showsBorder ? Palette.cgColor(Palette.border, for: effectiveAppearance) : nil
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
