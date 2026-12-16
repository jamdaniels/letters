import Cocoa

@MainActor
protocol SettingsPopoverDelegate: AnyObject {
    func settingsDidSelectTheme(_ theme: ThemePref)
    func settingsDidSelectFontSize(_ size: Int)
}

private final class SettingsViewController: NSViewController {
    weak var delegate: SettingsPopoverDelegate?

    private var theme: ThemePref
    private var fontSize: Int

    private let themeSegment = NSSegmentedControl(
        labels: ThemePref.allCases.map(\.label),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )

    private lazy var minusButton: CrispButton = {
        let button = CrispButton(
            symbolName: "minus",
            pointSize: 11,
            weight: .medium,
            accessibilityLabel: "Decrease Font Size",
            size: NSSize(width: 26, height: 24),
            target: self,
            action: #selector(decreaseFontSize)
        )
        button.showsBorder = true
        return button
    }()

    private lazy var sizeResetButton: CrispButton = {
        let button = CrispButton(
            title: "\(EditorDefaults.defaultFontSize) pt",
            accessibilityLabel: "Reset Font Size",
            size: NSSize(width: 52, height: 24),
            target: self,
            action: #selector(resetFontSize)
        )
        button.showsBorder = true
        return button
    }()

    private lazy var plusButton: CrispButton = {
        let button = CrispButton(
            symbolName: "plus",
            pointSize: 11,
            weight: .medium,
            accessibilityLabel: "Increase Font Size",
            size: NSSize(width: 26, height: 24),
            target: self,
            action: #selector(increaseFontSize)
        )
        button.showsBorder = true
        return button
    }()

    init(theme: ThemePref, fontSize: Int) {
        self.theme = theme
        self.fontSize = fontSize
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 116))
        self.view = root
        buildUI()
        syncControls()
    }

    private func makeLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func buildUI() {
        let content = NSStackView()
        content.translatesAutoresizingMaskIntoConstraints = false
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 12
        view.addSubview(content)

        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
        ])

        // Theme: Auto / Dark / Light
        let themeLabel = makeLabel("Theme")
        themeSegment.translatesAutoresizingMaskIntoConstraints = false
        themeSegment.segmentDistribution = .fillEqually
        themeSegment.target = self
        themeSegment.action = #selector(themeChanged)

        let themeGroup = NSStackView(views: [themeLabel, themeSegment])
        themeGroup.translatesAutoresizingMaskIntoConstraints = false
        themeGroup.orientation = .vertical
        themeGroup.alignment = .leading
        themeGroup.spacing = 6
        content.addArrangedSubview(themeGroup)
        NSLayoutConstraint.activate([
            themeGroup.widthAnchor.constraint(equalTo: content.widthAnchor),
            themeSegment.widthAnchor.constraint(equalTo: themeGroup.widthAnchor),
        ])

        // Font Size: - / 15 pt / +
        let sizeRow = NSView()
        sizeRow.translatesAutoresizingMaskIntoConstraints = false
        let sizeLabel = makeLabel("Font Size")
        sizeRow.addSubview(sizeLabel)
        sizeRow.addSubview(minusButton)
        sizeRow.addSubview(sizeResetButton)
        sizeRow.addSubview(plusButton)

        NSLayoutConstraint.activate([
            sizeRow.heightAnchor.constraint(equalToConstant: 24),
            sizeLabel.leadingAnchor.constraint(equalTo: sizeRow.leadingAnchor),
            sizeLabel.centerYAnchor.constraint(equalTo: sizeRow.centerYAnchor),

            plusButton.trailingAnchor.constraint(equalTo: sizeRow.trailingAnchor),
            plusButton.centerYAnchor.constraint(equalTo: sizeRow.centerYAnchor),

            sizeResetButton.trailingAnchor.constraint(equalTo: plusButton.leadingAnchor, constant: -4),
            sizeResetButton.centerYAnchor.constraint(equalTo: sizeRow.centerYAnchor),

            minusButton.trailingAnchor.constraint(equalTo: sizeResetButton.leadingAnchor, constant: -4),
            minusButton.centerYAnchor.constraint(equalTo: sizeRow.centerYAnchor),
        ])

        content.addArrangedSubview(sizeRow)
        sizeRow.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    }

    func update(theme: ThemePref, fontSize: Int) {
        self.theme = theme
        self.fontSize = fontSize
        guard isViewLoaded else { return }
        syncControls()
    }

    private func syncControls() {
        if let idx = ThemePref.allCases.firstIndex(of: theme) {
            themeSegment.selectedSegment = idx
        }
        sizeResetButton.setStyledTitle("\(fontSize) pt")
        minusButton.isEnabled = fontSize > EditorDefaults.minFontSize
        plusButton.isEnabled = fontSize < EditorDefaults.maxFontSize
        preferredContentSize = NSSize(width: 240, height: view.fittingSize.height)
    }

    @objc private func themeChanged() {
        let idx = themeSegment.selectedSegment
        guard idx >= 0, idx < ThemePref.allCases.count else { return }
        let selected = ThemePref.allCases[idx]
        guard selected != theme else { return }
        theme = selected
        delegate?.settingsDidSelectTheme(selected)
    }

    @objc private func decreaseFontSize() {
        delegate?.settingsDidSelectFontSize(fontSize - 1)
    }

    @objc private func increaseFontSize() {
        delegate?.settingsDidSelectFontSize(fontSize + 1)
    }

    @objc private func resetFontSize() {
        delegate?.settingsDidSelectFontSize(EditorDefaults.defaultFontSize)
    }
}

@MainActor
final class SettingsPopoverController {
    private let popover = NSPopover()
    private let contentVC: SettingsViewController

    weak var delegate: SettingsPopoverDelegate? {
        didSet { contentVC.delegate = delegate }
    }

    init(theme: ThemePref, fontSize: Int) {
        self.contentVC = SettingsViewController(theme: theme, fontSize: fontSize)
        popover.contentViewController = contentVC
        popover.behavior = .transient
        popover.animates = false
    }

    var appearance: NSAppearance? {
        get { popover.appearance }
        set { popover.appearance = newValue }
    }

    func toggle(relativeTo anchor: NSView) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .minY : .maxY)
        }
    }

    func close() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    func update(theme: ThemePref, fontSize: Int) {
        contentVC.update(theme: theme, fontSize: fontSize)
    }
}
