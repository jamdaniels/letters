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
    private lazy var minusButton = NSButton.makeSymbolButton(
        symbolName: "minus",
        pointSize: 11.5,
        weight: .medium,
        tooltip: "Decrease Font Size (⌘-)",
        target: self,
        action: #selector(decreaseFontSize)
    )
    private lazy var sizeResetButton = makeValueButton(
        tooltip: "Reset font size to \(LettersDefaults.fontSize) pt (⌘0)",
        action: #selector(resetFontSize)
    )
    private lazy var plusButton = NSButton.makeSymbolButton(
        symbolName: "plus",
        pointSize: 11.5,
        weight: .medium,
        tooltip: "Increase Font Size (⌘+)",
        target: self,
        action: #selector(increaseFontSize)
    )
    private let fontSegment = NSSegmentedControl(
        labels: FontPreset.allCases.map(\.label),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let customFontField = NSTextField()
    /// Like a search field's clear button: just the round glyph, no bezel.
    private lazy var clearCustomButton: NSButton = {
        let button = NSButton.makeSymbolButton(
            symbolName: "xmark.circle.fill",
            pointSize: 13,
            weight: .regular,
            tooltip: "Clear Custom Font",
            target: self,
            action: #selector(clearCustomFont)
        )
        button.isBordered = false
        button.contentTintColor = .tertiaryLabelColor
        return button
    }()
    private let customFontHint = NSTextField(labelWithString: "")
    private lazy var narrowerButton = NSButton.makeSymbolButton(
        symbolName: "minus",
        pointSize: 11.5,
        weight: .medium,
        tooltip: "Shorter Lines",
        target: self,
        action: #selector(decreaseContentWidth)
    )
    private lazy var widthResetButton = makeValueButton(
        tooltip: "Reset to \(LettersDefaults.contentWidth) characters per line",
        action: #selector(resetContentWidth)
    )
    private lazy var widerButton = NSButton.makeSymbolButton(
        symbolName: "plus",
        pointSize: 11.5,
        weight: .medium,
        tooltip: "Longer Lines",
        target: self,
        action: #selector(increaseContentWidth)
    )
    private let openModeSegment = NSSegmentedControl(
        labels: OpenMode.allCases.map(\.label),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let glassSwitch = NSSwitch()
    private let spellcheckSwitch = NSSwitch()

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
        syncControls(from: settings, updateCustomTextField: true)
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
        let themeLabel = makeSectionLabel("Theme")
        themeSegment.translatesAutoresizingMaskIntoConstraints = false
        themeSegment.segmentDistribution = .fillEqually
        themeSegment.target = self
        themeSegment.action = #selector(themeChanged)

        let themeGroup = makeVerticalGroup(label: themeLabel, control: themeSegment)
        content.addArrangedSubview(themeGroup)
        themeGroup.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        themeSegment.widthAnchor.constraint(equalTo: themeGroup.widthAnchor).isActive = true

        // 2. Font Size
        let sizeRow = makeStepperRow("Font Size", minus: minusButton, value: sizeResetButton, plus: plusButton, valueWidth: 52)
        content.addArrangedSubview(sizeRow)
        sizeRow.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true

        // 3. Font Family presets
        let familyLabel = makeSectionLabel("Font Family")
        fontSegment.translatesAutoresizingMaskIntoConstraints = false
        fontSegment.segmentDistribution = .fillEqually
        fontSegment.target = self
        fontSegment.action = #selector(fontPresetChanged)

        let familyGroup = makeVerticalGroup(label: familyLabel, control: fontSegment)
        content.addArrangedSubview(familyGroup)
        familyGroup.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        fontSegment.widthAnchor.constraint(equalTo: familyGroup.widthAnchor).isActive = true

        // 4. Custom Font Family native input + clear button
        let customLabel = makeSectionLabel("Custom Font")
        let customRow = NSView()
        customRow.translatesAutoresizingMaskIntoConstraints = false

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

        let customGroup = NSStackView(views: [customLabel, customRow, customFontHint])
        customGroup.translatesAutoresizingMaskIntoConstraints = false
        customGroup.orientation = .vertical
        customGroup.alignment = .leading
        customGroup.spacing = 5
        content.addArrangedSubview(customGroup)
        customGroup.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        customRow.widthAnchor.constraint(equalTo: customGroup.widthAnchor).isActive = true

        // 5. Line length
        let widthRow = makeStepperRow("Max Line Width", minus: narrowerButton, value: widthResetButton, plus: widerButton, valueWidth: 76)
        content.addArrangedSubview(widthRow)
        widthRow.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true

        // 6. Mode of newly opened files
        openModeSegment.translatesAutoresizingMaskIntoConstraints = false
        openModeSegment.segmentDistribution = .fillEqually
        openModeSegment.target = self
        openModeSegment.action = #selector(openModeChanged)

        let openModeGroup = makeVerticalGroup(label: makeSectionLabel("Open Files In"), control: openModeSegment)
        content.addArrangedSubview(openModeGroup)
        openModeGroup.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        openModeSegment.widthAnchor.constraint(equalTo: openModeGroup.widthAnchor).isActive = true

        // 7. Switches
        let glassRow = makeSwitchRow("Glass Sidebar", glassSwitch, action: #selector(glassSidebarToggled))
        let spellRow = makeSwitchRow("Spellcheck", spellcheckSwitch, action: #selector(spellcheckToggled))
        for row in [glassRow, spellRow] {
            content.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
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

    private func makeVerticalGroup(label: NSTextField, control: NSView) -> NSStackView {
        let stack = NSStackView(views: [label, control])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        return stack
    }

    func update(settings: Settings) {
        self.settings = settings
        guard isViewLoaded else { return }
        syncControls(from: settings, updateCustomTextField: !customFontField.isBeingEdited)
    }

    private func syncControls(from s: Settings, updateCustomTextField: Bool) {
        if let themeIdx = ThemePref.allCases.firstIndex(of: s.theme) {
            themeSegment.selectedSegment = themeIdx
        }
        sizeResetButton.title = "\(s.fontSize) pt"
        minusButton.isEnabled = s.fontSize > LettersDefaults.minFontSize
        plusButton.isEnabled = s.fontSize < LettersDefaults.maxFontSize

        widthResetButton.title = s.contentWidth.map { "\($0) chars" } ?? "Full"
        narrowerButton.isEnabled = s.contentWidth != LettersDefaults.minContentWidth
        widerButton.isEnabled = s.contentWidth != nil

        if let fontIdx = FontPreset.allCases.firstIndex(of: s.fontPreset) {
            fontSegment.selectedSegment = fontIdx
        }
        if updateCustomTextField {
            customFontField.stringValue = s.customFont
        }
        clearCustomButton.isHidden = s.customFont.isEmpty

        // The hint only reports whether a typed font was found.
        customFontHint.isHidden = s.customFont.isEmpty
        if !s.customFont.isEmpty {
            let resolved = FontResolver.resolve(settings: s)
            if resolved.matchedCustomFamily {
                let family = resolved.font.familyName ?? resolved.font.displayName ?? s.customFont
                customFontHint.stringValue = "Using \(family)"
                customFontHint.textColor = .controlAccentColor
            } else {
                customFontHint.stringValue = "Font not found — using \(s.fontPreset.label) fallback"
                customFontHint.textColor = .tertiaryLabelColor
            }
        }

        openModeSegment.selectedSegment = OpenMode.allCases.firstIndex(of: s.openMode) ?? 0
        glassSwitch.state = s.glassSidebar ? .on : .off
        spellcheckSwitch.state = s.spellcheck ? .on : .off
        // Fit the content: the hint row comes and goes.
        preferredContentSize = NSSize(width: view.frame.width, height: view.fittingSize.height)
    }

    // MARK: Actions
    // Each action reports the change; the delegate pushes the result back through `update(settings:)`.

    @objc private func themeChanged() {
        let idx = themeSegment.selectedSegment
        guard idx >= 0, idx < ThemePref.allCases.count else { return }
        settings.theme = ThemePref.allCases[idx]
        delegate?.settingsDidChange(settings)
    }

    @objc private func decreaseFontSize() { setFontSize(settings.fontSize - 1) }
    @objc private func increaseFontSize() { setFontSize(settings.fontSize + 1) }
    @objc private func resetFontSize() { setFontSize(LettersDefaults.fontSize) }

    private func setFontSize(_ size: Int) {
        var next = settings
        next.fontSize = size
        guard next != settings else { return }
        settings = next
        delegate?.settingsDidChange(settings)
    }

    @objc private func decreaseContentWidth() { setContentWidth(settings.steppedContentWidth(wider: false)) }
    @objc private func increaseContentWidth() { setContentWidth(settings.steppedContentWidth(wider: true)) }
    @objc private func resetContentWidth() { setContentWidth(LettersDefaults.contentWidth) }

    private func setContentWidth(_ width: Int?) {
        guard width != settings.contentWidth else { return }
        settings.contentWidth = width
        delegate?.settingsDidChange(settings)
    }

    @objc private func fontPresetChanged() {
        let idx = fontSegment.selectedSegment
        guard idx >= 0, idx < FontPreset.allCases.count else { return }
        settings.fontPreset = FontPreset.allCases[idx]
        delegate?.settingsDidChange(settings)
    }

    @objc private func clearCustomFont() {
        customFontCommit?.cancel()
        customFontField.stringValue = ""
        settings.customFont = ""
        delegate?.settingsDidChange(settings)
    }

    @objc private func openModeChanged() {
        settings.openMode = OpenMode.allCases[openModeSegment.selectedSegment]
        delegate?.settingsDidChange(settings)
    }

    @objc private func glassSidebarToggled() {
        settings.glassSidebar = (glassSwitch.state == .on)
        delegate?.settingsDidChange(settings)
    }

    @objc private func spellcheckToggled() {
        settings.spellcheck = (spellcheckSwitch.state == .on)
        delegate?.settingsDidChange(settings)
    }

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
        let value = customFontField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value != settings.customFont else { return }
        settings.customFont = value
        delegate?.settingsDidChange(settings)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            view.window?.makeFirstResponder(nil)
            return true
        }
        return false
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
        popover.animates = true
    }

    var appearance: NSAppearance? {
        get { popover.appearance }
        set { popover.appearance = newValue }
    }

    func toggle(relativeTo anchor: NSView) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            // Open upwards from the bottom-right gear (buttons use flipped coordinates).
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .minY : .maxY)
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
