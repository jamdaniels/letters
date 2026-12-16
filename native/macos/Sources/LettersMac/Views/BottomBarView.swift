import Cocoa

/// Minimal flat bottom strip containing only the Settings toggle button.
final class BottomBarView: NSView {
    static let height: CGFloat = 30

    var onSettingsToggle: (() -> Void)?

    private let topBorder = HairlineDividerView()
    private lazy var settingsButton = CrispButton(
        symbolName: "gearshape",
        pointSize: 12.5,
        weight: .regular,
        accessibilityLabel: "Settings",
        size: NSSize(width: 24, height: 24),
        target: self,
        action: #selector(settingsClicked)
    )

    var settingsAnchorView: NSView { settingsButton }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        addSubview(topBorder)
        addSubview(settingsButton)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: BottomBarView.height),

            topBorder.topAnchor.constraint(equalTo: topAnchor),
            topBorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBorder.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBorder.heightAnchor.constraint(equalToConstant: 1),

            settingsButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            settingsButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = Palette.cgColor(Palette.chromeBg, for: effectiveAppearance)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    @objc private func settingsClicked() {
        onSettingsToggle?()
    }
}
