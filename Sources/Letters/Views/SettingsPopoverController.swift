import Cocoa
import LettersCore

@MainActor
protocol SettingsPopoverDelegate: AnyObject {
    func settingsDidChange(_ newSettings: Settings)
}

final class SettingsViewController: NSViewController, NSTextFieldDelegate {
    weak var delegate: SettingsPopoverDelegate?
    private var settings: Settings

    private let themeSegment = NSSegmentedControl(
        labels: ThemePref.allCases.map(\.label),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private lazy var minusButton = makeSymbolButton("minus", tooltip: "Decrease Font Size (⌘-)", action: #selector(decreaseFontSize))
    private lazy var sizeResetButton = makeValueButton(
        tooltip: "Reset font size to \(LettersDefaults.fontSize) pt (⌘0)",
        action: #selector(resetFontSize)
    )
    private lazy var plusButton = makeSymbolButton("plus", tooltip: "Increase Font Size (⌘+)", action: #selector(increaseFontSize))
    private let fontSegment = NSSegmentedControl(
        labels: FontPreset.allCases.map(\.label),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let customFontField = NSTextField()
    /// Like a search field's clear button: just the round glyph, no bezel.
    private lazy var clearCustomButton: NSButton = {
        let button = makeSymbolButton(
            "xmark.circle.fill", pointSize: 13, weight: .regular, tooltip: "Clear Custom Font", action: #selector(clearCustomFont)
        )
        button.isBordered = false
        button.contentTintColor = .tertiaryLabelColor
        return button
    }()
    private let customFontHint = NSTextField(labelWithString: "")
    private lazy var narrowerButton = makeSymbolButton("minus", tooltip: "Shorter Lines", action: #selector(decreaseContentWidth))
    private lazy var widthResetButton = makeValueButton(
        tooltip: "Reset to \(LettersDefaults.contentWidth) characters per line",
        action: #selector(resetContentWidth)
    )
    private lazy var widerButton = makeSymbolButton("plus", tooltip: "Longer Lines", action: #selector(increaseContentWidth))
    private let openModeSegment = NSSegmentedControl(
        labels: OpenMode.allCases.map(\.label),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let glassSwitch = NSSwitch()
    private let spellcheckSwitch = NSSwitch()
    private let updatesSwitch = NSSwitch()

    private var customFontCommit: Task<Void, Never>?

    init(settings: Settings) {
        self.settings = settings
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 276, height: 268))
        self.view = root
        buildUI()
        syncControls()
    }

    /// Sparkle keeps this setting itself, and can change it too.
    override func viewWillAppear() {
        super.viewWillAppear()
        updatesSwitch.state = Updater.shared.checksAutomatically ? .on : .off
    }

    /// The popover would focus its first text field (Custom Font); open with nothing focused. Tab still reaches it.
    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(nil)
    }

    private func makeSectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = .secondaryLabelColor
        return label
    }

    /// An SF Symbol with a bezel only under the mouse.
    private func makeSymbolButton(
        _ symbolName: String, pointSize: CGFloat = 11.5, weight: NSFont.Weight = .medium, tooltip: String, action: Selector
    ) -> NSButton {
        let button = NSButton(frame: .zero)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = true
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.imagePosition = .imageOnly
        button.toolTip = tooltip
        button.target = self
        button.action = action
        button.image = .symbol(symbolName, pointSize: pointSize, weight: weight, label: tooltip)
        button.contentTintColor = Palette.textSecondary
        return button
    }

    /// The value between the minus and plus buttons; clicking it restores the default.
    private func makeValueButton(tooltip: String, action: Selector) -> NSButton {
        let btn = NSButton(title: "", target: self, action: action)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.bezelStyle = .accessoryBarAction
        btn.isBordered = true
        btn.showsBorderOnlyWhileMouseInside = true
        btn.focusRingType = .none
        btn.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        btn.toolTip = tooltip
        return btn
    }

    private func makeStepperRow(_ title: String, minus: NSButton, value: NSButton, plus: NSButton, valueWidth: CGFloat) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let label = makeSectionLabel(title)
        [label, minus, value, plus].forEach(row.addSubview)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 26),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),

            plus.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            plus.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            plus.widthAnchor.constraint(equalToConstant: 26),
            plus.heightAnchor.constraint(equalToConstant: 24),

            value.trailingAnchor.constraint(equalTo: plus.leadingAnchor, constant: -2),
            value.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            value.widthAnchor.constraint(equalToConstant: valueWidth),
            value.heightAnchor.constraint(equalToConstant: 24),

            minus.trailingAnchor.constraint(equalTo: value.leadingAnchor, constant: -2),
            minus.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            minus.widthAnchor.constraint(equalToConstant: 26),
            minus.heightAnchor.constraint(equalToConstant: 24),
        ])
        return row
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

        // 1. Theme
        addSegmentGroup("Theme", themeSegment, action: #selector(themeChanged), to: content)

        // 2. Font Size
        let sizeRow = makeStepperRow("Font Size", minus: minusButton, value: sizeResetButton, plus: plusButton, valueWidth: 52)
        addRow(sizeRow, to: content)

        // 3. Font Family presets
        addSegmentGroup("Font Family", fontSegment, action: #selector(fontPresetChanged), to: content)

        // 4. Custom Font Family native input + clear button
        let customRow = NSView()
        customRow.translatesAutoresizingMaskIntoConstraints = false

        customFontField.cell = ClearableFieldCell(textCell: "")
        customFontField.isEditable = true
        customFontField.isBezeled = true
        customFontField.setAccessibilityLabel("Custom Font")
        customFontField.translatesAutoresizingMaskIntoConstraints = false
        customFontField.bezelStyle = .roundedBezel
        customFontField.font = NSFont.systemFont(ofSize: 12.5)
        customFontField.placeholderString = "JetBrains Mono"
        customFontField.usesSingleLineMode = true
        customFontField.lineBreakMode = .byClipping
        customFontField.delegate = self

        customRow.addSubview(customFontField)
        customRow.addSubview(clearCustomButton)

        NSLayoutConstraint.activate([
            customRow.heightAnchor.constraint(equalToConstant: 24),
            customFontField.leadingAnchor.constraint(equalTo: customRow.leadingAnchor),
            customFontField.centerYAnchor.constraint(equalTo: customRow.centerYAnchor),
            customFontField.trailingAnchor.constraint(equalTo: customRow.trailingAnchor),

            clearCustomButton.trailingAnchor.constraint(equalTo: customFontField.trailingAnchor, constant: -4),
            clearCustomButton.centerYAnchor.constraint(equalTo: customFontField.centerYAnchor),
            clearCustomButton.widthAnchor.constraint(equalToConstant: 20),
            clearCustomButton.heightAnchor.constraint(equalToConstant: 20),
        ])

        customFontHint.translatesAutoresizingMaskIntoConstraints = false
        customFontHint.font = NSFont.systemFont(ofSize: 10.5)
        customFontHint.textColor = .tertiaryLabelColor
        customFontHint.lineBreakMode = .byTruncatingTail

        let customGroup = addGroup("Custom Font", customRow, to: content)
        customGroup.addArrangedSubview(customFontHint)

        // 5. Line length
        let widthRow = makeStepperRow("Max Line Width", minus: narrowerButton, value: widthResetButton, plus: widerButton, valueWidth: 76)
        addRow(widthRow, to: content)

        // 6. Mode of newly opened files
        addSegmentGroup("Open Files In", openModeSegment, action: #selector(openModeChanged), to: content)

        // 7. Switches
        addRow(makeSwitchRow("Glass Sidebar", glassSwitch, action: #selector(glassSidebarToggled)), to: content)
        addRow(makeSwitchRow("Spellcheck", spellcheckSwitch, action: #selector(spellcheckToggled)), to: content)
        if Updater.shared.isAvailable {
            addRow(makeSwitchRow("Check for Updates", updatesSwitch, action: #selector(updatesToggled)), to: content)
        }
    }

    /// Adds a view as wide as the stack.
    private func addRow(_ row: NSView, to stack: NSStackView) {
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    /// Adds a label with a control below it.
    @discardableResult
    private func addGroup(_ title: String, _ control: NSView, to content: NSStackView) -> NSStackView {
        let group = NSStackView(views: [makeSectionLabel(title)])
        group.translatesAutoresizingMaskIntoConstraints = false
        group.orientation = .vertical
        group.alignment = .leading
        group.spacing = 5
        addRow(control, to: group)
        addRow(group, to: content)
        return group
    }

    private func makeSwitchRow(_ title: String, _ control: NSSwitch, action: Selector) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let label = makeSectionLabel(title)
        control.translatesAutoresizingMaskIntoConstraints = false
        control.controlSize = .small
        control.target = self
        control.action = action
        control.setAccessibilityLabel(title)

        row.addSubview(label)
        row.addSubview(control)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 24),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    private func addSegmentGroup(_ title: String, _ control: NSSegmentedControl, action: Selector, to content: NSStackView) {
        control.translatesAutoresizingMaskIntoConstraints = false
        control.segmentDistribution = .fillEqually
        control.target = self
        control.action = action
        control.setAccessibilityLabel(title)

        addGroup(title, control, to: content)
    }

    func update(settings: Settings) {
        self.settings = settings
        guard isViewLoaded else { return }
        syncControls()
    }

    private func syncControls() {
        if let themeIdx = ThemePref.allCases.firstIndex(of: settings.theme) {
            themeSegment.selectedSegment = themeIdx
        }
        sizeResetButton.title = "\(settings.fontSize) pt"
        sizeResetButton.setAccessibilityLabel("Font Size, \(sizeResetButton.title)")
        minusButton.isEnabled = settings.fontSize > LettersDefaults.minFontSize
        plusButton.isEnabled = settings.fontSize < LettersDefaults.maxFontSize

        widthResetButton.title = settings.contentWidth.map { "\($0) chars" } ?? "Full"
        widthResetButton.setAccessibilityLabel("Max Line Width, \(widthResetButton.title)")
        narrowerButton.isEnabled = settings.contentWidth != LettersDefaults.minContentWidth
        widerButton.isEnabled = settings.contentWidth != nil

        if let fontIdx = FontPreset.allCases.firstIndex(of: settings.fontPreset) {
            fontSegment.selectedSegment = fontIdx
        }
        if !customFontField.isBeingEdited {
            customFontField.stringValue = settings.customFont
        }
        clearCustomButton.isHidden = settings.customFont.isEmpty

        // The hint only reports whether a typed font was found.
        customFontHint.isHidden = settings.customFont.isEmpty
        if !settings.customFont.isEmpty {
            let resolved = FontResolver.resolve(settings: settings)
            if resolved.matchedCustomFamily {
                let family = resolved.font.familyName ?? resolved.font.displayName ?? settings.customFont
                customFontHint.stringValue = "Using \(family)"
                customFontHint.textColor = .controlAccentColor
            } else {
                customFontHint.stringValue = "Font not found — using \(settings.fontPreset.label) fallback"
                customFontHint.textColor = .tertiaryLabelColor
            }
        }

        openModeSegment.selectedSegment = OpenMode.allCases.firstIndex(of: settings.openMode) ?? 0
        glassSwitch.state = settings.glassSidebar ? .on : .off
        spellcheckSwitch.state = settings.spellcheck ? .on : .off
        // Fit the content: the hint row comes and goes.
        preferredContentSize = NSSize(width: view.frame.width, height: view.fittingSize.height)
    }

    // MARK: Actions
    // Each action reports the change; the delegate pushes the result back through `update(settings:)`.

    private func change(_ edit: (inout Settings) -> Void) {
        var next = settings
        edit(&next)
        guard next != settings else { return }
        settings = next
        delegate?.settingsDidChange(next)
    }

    @objc private func themeChanged() {
        let idx = themeSegment.selectedSegment
        guard idx >= 0, idx < ThemePref.allCases.count else { return }
        change { $0.theme = ThemePref.allCases[idx] }
    }

    @objc private func decreaseFontSize() { change { $0.fontSize -= 1 } }
    @objc private func increaseFontSize() { change { $0.fontSize += 1 } }
    @objc private func resetFontSize() { change { $0.fontSize = LettersDefaults.fontSize } }

    @objc private func decreaseContentWidth() { change { $0.contentWidth = $0.steppedContentWidth(wider: false) } }
    @objc private func increaseContentWidth() { change { $0.contentWidth = $0.steppedContentWidth(wider: true) } }
    @objc private func resetContentWidth() { change { $0.contentWidth = LettersDefaults.contentWidth } }

    @objc private func fontPresetChanged() {
        let idx = fontSegment.selectedSegment
        guard idx >= 0, idx < FontPreset.allCases.count else { return }
        change { $0.fontPreset = FontPreset.allCases[idx] }
    }

    @objc private func clearCustomFont() {
        customFontCommit?.cancel()
        customFontField.stringValue = ""
        change { $0.customFont = "" }
    }

    @objc private func openModeChanged() { change { $0.openMode = OpenMode.allCases[openModeSegment.selectedSegment] } }
    @objc private func glassSidebarToggled() { change { $0.glassSidebar = glassSwitch.state == .on } }
    @objc private func updatesToggled() { Updater.shared.checksAutomatically = updatesSwitch.state == .on }
    @objc private func spellcheckToggled() { change { $0.spellcheck = spellcheckSwitch.state == .on } }

    // MARK: NSTextFieldDelegate

    /// Font resolution is expensive, so typing is committed after a short pause (or when editing ends).
    func controlTextDidChange(_ obj: Notification) {
        clearCustomButton.isHidden = customFontField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        customFontCommit?.cancel()
        customFontCommit = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.commitCustomFont()
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        commitCustomFont()
    }

    private func commitCustomFont() {
        customFontCommit?.cancel()
        customFontCommit = nil
        change { $0.customFont = customFontField.stringValue }  // gets trimmed
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            view.window?.makeFirstResponder(nil)
            return true
        }
        return false
    }
}

/// Keeps the text clear of the clear button over the field's end.
private final class ClearableFieldCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        var rect = super.drawingRect(forBounds: rect)
        rect.size.width -= 20
        return rect
    }
}

@MainActor
final class SettingsPopoverController {
    private let popover = NSPopover()
    private let contentVC: SettingsViewController

    weak var delegate: SettingsPopoverDelegate? {
        didSet { contentVC.delegate = delegate }
    }

    init(settings: Settings) {
        self.contentVC = SettingsViewController(settings: settings)
        popover.contentViewController = contentVC
        popover.behavior = .transient
    }

    var appearance: NSAppearance? {
        get { popover.appearance }
        set { popover.appearance = newValue }
    }

    func toggle(relativeTo anchor: NSView, opensUpwards: Bool) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            // Upwards from the button in the sidebar, downwards from the toolbar (buttons use flipped coordinates).
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped == opensUpwards ? .minY : .maxY)
        }
    }

    func close() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    func update(settings: Settings) {
        contentVC.update(settings: settings)
    }
}
