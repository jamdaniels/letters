import Cocoa

@MainActor
protocol TabBarViewDelegate: AnyObject {
    func tabBarDidSelectTab(id: UInt64)
    func tabBarDidRequestCloseTab(id: UInt64)
    func tabBarDidRequestNewTab()
}

// MARK: - Single Tab

private final class TabItemView: NSView {
    static let height: CGFloat = 26

    private var tab: TabPresentation
    private var isActive: Bool
    private var isHovered = false

    weak var delegate: TabBarViewDelegate?

    private let titleField = NSTextField(labelWithString: "")
    private lazy var closeButton = CrispButton(
        symbolName: "xmark",
        pointSize: 9,
        weight: .semibold,
        accessibilityLabel: "Close Tab",
        size: NSSize(width: 18, height: 18),
        target: self,
        action: #selector(closeClicked)
    )

    init(tab: TabPresentation, isActive: Bool) {
        self.tab = tab
        self.isActive = isActive
        super.init(frame: .zero)
        setupViews()
        configure(tab: tab, isActive: isActive)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 2
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
        )

        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilitySubrole(.tabButtonSubrole)

        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.font = .systemFont(ofSize: 12, weight: .medium)
        titleField.lineBreakMode = .byTruncatingTail
        titleField.usesSingleLineMode = true
        titleField.cell?.isScrollable = false
        titleField.cell?.setAccessibilityElement(false)
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(titleField)

        addSubview(closeButton)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: TabItemView.height),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 76),
            widthAnchor.constraint(lessThanOrEqualToConstant: 180),

            titleField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleField.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4),

            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    func configure(tab: TabPresentation, isActive: Bool) {
        self.tab = tab
        self.isActive = isActive
        if titleField.stringValue != tab.title {
            titleField.stringValue = tab.title
        }
        setAccessibilityLabel(tab.title)
        setAccessibilitySelected(isActive)
        titleField.textColor = isActive ? Palette.text : Palette.textSecondary
        closeButton.isHidden = !(isActive || isHovered)
        needsDisplay = true
    }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let bg: NSColor = isActive ? Palette.tabActive : (isHovered ? Palette.hoverFill : .clear)
        layer?.backgroundColor = Palette.cgColor(bg, for: effectiveAppearance)
        layer?.borderWidth = isActive ? 1 : 0
        layer?.borderColor = isActive ? Palette.cgColor(Palette.tabActiveBorder, for: effectiveAppearance) : nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === closeButton { return hit }
        return self
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        closeButton.isHidden = false
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        closeButton.isHidden = !isActive
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        delegate?.tabBarDidSelectTab(id: tab.id)
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2, bounds.contains(convert(event.locationInWindow, from: nil)) {
            closeClicked()
            return
        }
        super.otherMouseUp(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        delegate?.tabBarDidSelectTab(id: tab.id)
        return true
    }

    @objc private func closeClicked() {
        delegate?.tabBarDidRequestCloseTab(id: tab.id)
    }
}

// MARK: - Horizontal Tab Scroll View

private final class TabScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard let docView = documentView else { return super.scrollWheel(with: event) }
        let maxX = max(0, docView.frame.width - contentView.bounds.width)
        guard maxX > 0 else { return }
        var delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas { delta *= horizontalLineScroll }
        var origin = contentView.bounds.origin
        origin.x = min(max(0, origin.x - delta), maxX)
        contentView.scroll(to: origin)
        reflectScrolledClipView(contentView)
    }
}

// MARK: - Hairline Divider

final class HairlineDividerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = Palette.cgColor(Palette.border, for: effectiveAppearance)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

// MARK: - Flat Top Tab Bar

final class TabBarView: NSView {
    static let height: CGFloat = 34

    weak var delegate: TabBarViewDelegate? {
        didSet { tabViews.values.forEach { $0.delegate = delegate } }
    }

    private let scrollView = TabScrollView()
    private let stackView = NSStackView()
    private let bottomBorder = HairlineDividerView()
    private lazy var newTabButton = CrispButton(
        symbolName: "plus",
        pointSize: 11.5,
        weight: .medium,
        accessibilityLabel: "New Tab",
        size: NSSize(width: 26, height: 26),
        target: self,
        action: #selector(newTabClicked)
    )

    private var tabViews: [UInt64: TabItemView] = [:]
    private var orderedIDs: [UInt64] = []
    private var activeID: UInt64?
    private var scrollWidthConstraint: NSLayoutConstraint!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Tabs")

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.verticalScrollElasticity = .none
        scrollView.horizontalLineScroll = 40
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentView.drawsBackground = false
        scrollView.setAccessibilityElement(false)

        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = 4
        scrollView.documentView = stackView

        addSubview(scrollView)
        addSubview(newTabButton)
        addSubview(bottomBorder)

        scrollWidthConstraint = scrollView.widthAnchor.constraint(equalToConstant: 80)
        scrollWidthConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: TabBarView.height),

            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            scrollView.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            scrollView.bottomAnchor.constraint(equalTo: bottomBorder.topAnchor, constant: -3),
            scrollWidthConstraint,

            stackView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            stackView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentView.bottomAnchor),

            newTabButton.leadingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: 4),
            newTabButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            newTabButton.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),

            bottomBorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomBorder.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomBorder.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomBorder.heightAnchor.constraint(equalToConstant: 1),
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

    func reload(tabs: [TabPresentation], activeID: UInt64) {
        let newIDs = tabs.map(\.id)
        if newIDs != orderedIDs {
            let remaining = Set(newIDs)
            for oldID in orderedIDs where !remaining.contains(oldID) {
                if let view = tabViews.removeValue(forKey: oldID) {
                    stackView.removeArrangedSubview(view)
                    view.removeFromSuperview()
                }
            }

            for (index, tab) in tabs.enumerated() {
                if let existing = tabViews[tab.id] {
                    if stackView.arrangedSubviews.count > index, stackView.arrangedSubviews[index] !== existing {
                        stackView.removeArrangedSubview(existing)
                        stackView.insertArrangedSubview(existing, at: index)
                    }
                } else {
                    let view = TabItemView(tab: tab, isActive: tab.id == activeID)
                    view.delegate = delegate
                    stackView.insertArrangedSubview(view, at: index)
                    tabViews[tab.id] = view
                }
            }
            orderedIDs = newIDs
            setAccessibilityTabs(stackView.arrangedSubviews)
        }

        for tab in tabs {
            tabViews[tab.id]?.configure(tab: tab, isActive: tab.id == activeID)
        }

        stackView.layoutSubtreeIfNeeded()
        scrollWidthConstraint.constant = max(76, ceil(stackView.fittingSize.width))

        if self.activeID != activeID {
            self.activeID = activeID
            if let target = tabViews[activeID] {
                layoutSubtreeIfNeeded()
                target.scrollToVisible(target.bounds)
            }
        }
    }

    @objc private func newTabClicked() {
        delegate?.tabBarDidRequestNewTab()
    }
}
