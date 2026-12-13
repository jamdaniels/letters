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
    private lazy var sizeResetButton: NSButton = {
        let btn = NSButton(title: "15 pt", target: self, action: #selector(resetFontSize))
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.bezelStyle = .accessoryBarAction
        btn.isBordered = true
        btn.showsBorderOnlyWhileMouseInside = true
        btn.focusRingType = .none
        btn.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        btn.toolTip = "Reset font size to \(LettersDefaults.fontSize) pt (⌘0)"
        return btn
    }()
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
    private let spellcheckSwitch = NSSwitch()

    private var isSyncingControls = false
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
        let sizeRow = NSView()
        sizeRow.translatesAutoresizingMaskIntoConstraints = false
        let sizeLabel = makeSectionLabel("Font Size")
        sizeRow.addSubview(sizeLabel)
        sizeRow.addSubview(minusButton)
        sizeRow.addSubview(sizeResetButton)
        sizeRow.addSubview(plusButton)

        NSLayoutConstraint.activate([
            sizeRow.heightAnchor.constraint(equalToConstant: 26),
            sizeLabel.leadingAnchor.constraint(equalTo: sizeRow.leadingAnchor),
            sizeLabel.centerYAnchor.constraint(equalTo: sizeRow.centerYAnchor),

            plusButton.trailingAnchor.constraint(equalTo: sizeRow.trailingAnchor),
            plusButton.centerYAnchor.constraint(equalTo: sizeRow.centerYAnchor),
            plusButton.widthAnchor.constraint(equalToConstant: 26),
            plusButton.heightAnchor.constraint(equalToConstant: 24),

            sizeResetButton.trailingAnchor.constraint(equalTo: plusButton.leadingAnchor, constant: -2),
            sizeResetButton.centerYAnchor.constraint(equalTo: sizeRow.centerYAnchor),
            sizeResetButton.widthAnchor.constraint(equalToConstant: 52),
            sizeResetButton.heightAnchor.constraint(equalToConstant: 24),

            minusButton.trailingAnchor.constraint(equalTo: sizeResetButton.leadingAnchor, constant: -2),
            minusButton.centerYAnchor.constraint(equalTo: sizeRow.centerYAnchor),
            minusButton.widthAnchor.constraint(equalToConstant: 26),
            minusButton.heightAnchor.constraint(equalToConstant: 24),
        ])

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

        // 5. Spellcheck native NSSwitch toggle
        let spellRow = NSView()
        spellRow.translatesAutoresizingMaskIntoConstraints = false
        let spellLabel = makeSectionLabel("Spellcheck")
        spellcheckSwitch.translatesAutoresizingMaskIntoConstraints = false
        spellcheckSwitch.controlSize = .small
        spellcheckSwitch.target = self
        spellcheckSwitch.action = #selector(spellcheckToggled)

        spellRow.addSubview(spellLabel)
        spellRow.addSubview(spellcheckSwitch)
        NSLayoutConstraint.activate([
            spellRow.heightAnchor.constraint(equalToConstant: 24),
            spellLabel.leadingAnchor.constraint(equalTo: spellRow.leadingAnchor),
            spellLabel.centerYAnchor.constraint(equalTo: spellRow.centerYAnchor),
            spellcheckSwitch.trailingAnchor.constraint(equalTo: spellRow.trailingAnchor),
            spellcheckSwitch.centerYAnchor.constraint(equalTo: spellRow.centerYAnchor),
        ])

        content.addArrangedSubview(spellRow)
        spellRow.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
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
        syncControls(from: settings, updateCustomTextField: !isEditingCustomFontField())
    }

    private func isEditingCustomFontField() -> Bool {
        guard let editor = customFontField.currentEditor() else { return false }
        return view.window?.firstResponder === editor
    }

    private func syncControls(from s: Settings, updateCustomTextField: Bool) {
        isSyncingControls = true
        defer { isSyncingControls = false }

        if let themeIdx = ThemePref.allCases.firstIndex(of: s.theme) {
            themeSegment.selectedSegment = themeIdx
        }
        sizeResetButton.title = "\(s.fontSize) pt"
        minusButton.isEnabled = s.fontSize > LettersDefaults.minFontSize
        plusButton.isEnabled = s.fontSize < LettersDefaults.maxFontSize

        if let fontIdx = FontPreset.allCases.firstIndex(of: s.fontPreset) {
            fontSegment.selectedSegment = fontIdx
        }
        if updateCustomTextField {
            customFontField.stringValue = s.customFont
        }
        let trimmedCustom = s.customFont.trimmingCharacters(in: .whitespacesAndNewlines)
        clearCustomButton.isHidden = trimmedCustom.isEmpty

        // The hint only reports whether a typed font was found.
        customFontHint.isHidden = trimmedCustom.isEmpty
        if !trimmedCustom.isEmpty {
            let resolved = FontResolver.resolve(settings: s)
            if resolved.matchedCustomFamily {
                let family = resolved.font.familyName ?? resolved.font.displayName ?? trimmedCustom
                customFontHint.stringValue = "Using \(family)"
                customFontHint.textColor = .controlAccentColor
            } else {
                customFontHint.stringValue = "Font not found — using \(s.fontPreset.label) fallback"
                customFontHint.textColor = .tertiaryLabelColor
            }
        }

        spellcheckSwitch.state = s.spellcheck ? .on : .off
        // Fit the content: the hint row comes and goes.
        preferredContentSize = NSSize(width: view.frame.width, height: view.fittingSize.height)
    }

    // MARK: Actions

    @objc private func themeChanged() {
        guard !isSyncingControls else { return }
        let idx = themeSegment.selectedSegment
        guard idx >= 0, idx < ThemePref.allCases.count else { return }
        settings.theme = ThemePref.allCases[idx]
        delegate?.settingsDidChange(settings)
    }

    @objc private func decreaseFontSize() {
        adjustFontSize(delta: -1)
    }

    @objc private func increaseFontSize() {
        adjustFontSize(delta: 1)
    }

    private func adjustFontSize(delta: Int) {
        let next = Settings.clampFontSize(settings.fontSize + delta)
        guard next != settings.fontSize else { return }
        settings.fontSize = next
        syncControls(from: settings, updateCustomTextField: false)
        delegate?.settingsDidChange(settings)
    }

    @objc private func resetFontSize() {
        guard settings.fontSize != LettersDefaults.fontSize else { return }
        settings.fontSize = LettersDefaults.fontSize
        syncControls(from: settings, updateCustomTextField: false)
        delegate?.settingsDidChange(settings)
    }

    @objc private func fontPresetChanged() {
        guard !isSyncingControls else { return }
        let idx = fontSegment.selectedSegment
        guard idx >= 0, idx < FontPreset.allCases.count else { return }
        settings.fontPreset = FontPreset.allCases[idx]
        syncControls(from: settings, updateCustomTextField: false)
        delegate?.settingsDidChange(settings)
    }

    @objc private func clearCustomFont() {
        customFontCommit?.cancel()
        settings.customFont = ""
        customFontField.stringValue = ""
        syncControls(from: settings, updateCustomTextField: true)
        delegate?.settingsDidChange(settings)
    }

    @objc private func spellcheckToggled() {
        guard !isSyncingControls else { return }
        settings.spellcheck = (spellcheckSwitch.state == .on)
        delegate?.settingsDidChange(settings)
    }

    // MARK: NSTextFieldDelegate

    /// Font resolution is expensive, so typing is committed after a short pause (or when editing ends).
    func controlTextDidChange(_ obj: Notification) {
        guard !isSyncingControls else { return }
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
        syncControls(from: settings, updateCustomTextField: false)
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

    func toggle(relativeTo anchor: NSView, appearance: NSAppearance?) {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.appearance = appearance
            // Open upwards from the bottom-right gear (buttons use flipped coordinates).
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .minY : .maxY)
        }
    }

    func close() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    func update(settings: Settings, appearance: NSAppearance?) {
        popover.appearance = appearance
        contentVC.update(settings: settings)
    }
}
