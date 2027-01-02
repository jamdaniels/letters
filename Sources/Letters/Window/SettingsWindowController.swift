import Cocoa
import LettersCore
import SwiftUI

@MainActor
protocol SettingsWindowDelegate: AnyObject {
    func settingsDidChange(_ newSettings: LettersCore.Settings)
}

@MainActor
@Observable
final class SettingsModel {
    var settings: LettersCore.Settings
    var customFontDraft: String
    var checksForUpdates: Bool
    var isEditingCustomFont = false

    @ObservationIgnored weak var delegate: SettingsWindowDelegate?
    @ObservationIgnored private var customFontCommit: Task<Void, Never>?

    init(settings: LettersCore.Settings) {
        self.settings = settings
        self.customFontDraft = settings.customFont
        self.checksForUpdates = Updater.shared.checksAutomatically
    }

    /// Whether a typed font was found.
    var customFontHint: String? {
        guard !settings.customFont.isEmpty else { return nil }
        let resolved = FontResolver.resolve(settings: settings)
        guard resolved.matchedCustomFamily else { return "Font not found — using \(settings.fontPreset.label) fallback" }
        return "Using \(resolved.font.familyName ?? resolved.font.displayName ?? settings.customFont)"
    }

    func update(settings: LettersCore.Settings) {
        self.settings = settings
        if !isEditingCustomFont {
            customFontDraft = settings.customFont
        }
    }

    func change(_ edit: (inout LettersCore.Settings) -> Void) {
        var next = settings
        edit(&next)
        guard next != settings else { return }
        settings = next
        delegate?.settingsDidChange(next)
    }

    /// Font resolution is expensive, so typing is committed after a short pause (or when editing ends).
    func customFontDraftDidChange() {
        customFontCommit?.cancel()
        customFontCommit = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.commitCustomFont()
        }
    }

    func commitCustomFont() {
        customFontCommit?.cancel()
        change { $0.customFont = customFontDraft }  // gets trimmed
        if !isEditingCustomFont {
            customFontDraft = settings.customFont
        }
    }

    func clearCustomFont() {
        customFontDraft = ""
        commitCustomFont()
    }

    /// Sparkle keeps this setting itself, and can change it too.
    func syncUpdates() {
        checksForUpdates = Updater.shared.checksAutomatically
    }

    func setChecksForUpdates(_ enabled: Bool) {
        checksForUpdates = enabled
        Updater.shared.checksAutomatically = enabled
    }
}

/// Ends typing in the font field with a click anywhere else. AppKit would leave the field focused, as the other controls
/// don't take the focus from it.
private final class SettingsWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, let field = (firstResponder as? NSTextView)?.delegate as? NSTextField,
           !field.bounds.contains(field.convert(event.locationInWindow, from: nil)) {
            makeFirstResponder(nil)
        }
        super.sendEvent(event)
    }
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    private static let frameAutosaveName = "LettersSettingsWindow"
    let model: SettingsModel

    weak var delegate: SettingsWindowDelegate? {
        get { model.delegate }
        set { model.delegate = newValue }
    }

    init(settings: LettersCore.Settings) {
        model = SettingsModel(settings: settings)

        // The window follows the size of the content; the hint row comes and goes.
        let hostingController = NSHostingController(rootView: SettingsView(model: model))
        hostingController.sizingOptions = .preferredContentSize

        let window = SettingsWindow(contentViewController: hostingController)
        window.styleMask = [.titled, .closable]
        window.title = "Settings"
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false

        super.init(window: window)
        window.delegate = self

        window.center()
        window.setFrameAutosaveName(Self.frameAutosaveName)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func showWindow(_ sender: Any?) {
        let wasVisible = window?.isVisible == true
        super.showWindow(sender)
        if !wasVisible {
            // Keep Custom Font unfocused when opening; Tab still reaches it.
            window?.makeFirstResponder(nil)
        }
    }

    func update(settings: LettersCore.Settings) {
        model.update(settings: settings)
    }

    // MARK: - Actions & Validation

    /// File > Close Tab (⌘W) closes this window.
    @objc func closeTab(_ sender: Any?) {
        window?.performClose(sender)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(closeTab(_:)) {
            menuItem.title = "Close"
        }
        return true
    }

    // MARK: - NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        model.syncUpdates()
    }

    func windowWillClose(_ notification: Notification) {
        model.commitCustomFont()
    }
}

private struct SettingsView: View {
    static let contentWidth: CGFloat = 460
    /// Controls with three choices, the font field and the slider share one width; two choices take two thirds of it.
    private static let controlWidth: CGFloat = 198
    private static let compactControlWidth: CGFloat = 132

    let model: SettingsModel

    var body: some View {
        Form {
            Section("Appearance") {
                segmentedPicker("Mode", \.theme, label: \.label, width: Self.controlWidth)

                VStack(alignment: .leading, spacing: 10) {
                    Text("Theme")
                        .accessibilityHidden(true)
                    ThemePicker(selection: binding(\.colorTheme))
                }

                Toggle("Glass Sidebar", isOn: binding(\.glassSidebar))
            }

            Section("Typography") {
                segmentedPicker("Font Family", \.fontPreset, label: \.label, width: Self.controlWidth)

                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Custom Font") {
                        customFontField
                    }
                    if let hint = model.customFontHint {
                        Text(hint)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent("Font Size") {
                    fontSizeControl
                }

                LabeledContent("Max Line Width") {
                    maxLineWidthControl
                }
            }

            Section("Editor") {
                segmentedPicker("Open Files In", \.openMode, label: \.label, width: Self.compactControlWidth)

                Toggle("Autosave", isOn: binding(\.autosave))

                Toggle("Spellcheck", isOn: binding(\.spellcheck))
            }

            if Updater.shared.isAvailable {
                Section("Updates") {
                    Toggle("Check for Updates", isOn: Binding(
                        get: { model.checksForUpdates },
                        set: { model.setChecksForUpdates($0) }
                    ))
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: Self.contentWidth)
    }

    private func segmentedPicker<Value: CaseIterable & Hashable>(
        _ title: String, _ keyPath: WritableKeyPath<LettersCore.Settings, Value>, label: KeyPath<Value, String>, width: CGFloat
    ) -> some View {
        LabeledContent(title) {
            Picker(title, selection: binding(keyPath)) {
                ForEach(Array(Value.allCases), id: \.self) { value in
                    Text(value[keyPath: label]).tag(value)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .buttonSizing(.flexible)
            .frame(width: width)
        }
    }

    private var customFontField: some View {
        CustomFontField(model: model, text: model.customFontDraft)
            .overlay(alignment: .trailing) {
                if !model.customFontDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        model.clearCustomFont()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.borderless)
                    .padding(.trailing, 6)
                    .help("Clear Custom Font")
                    .accessibilityLabel("Clear Custom Font")
                }
            }
            .frame(width: Self.controlWidth)
    }

    private var fontSizeControl: some View {
        FontSizeSegmentedControl(
            width: Self.compactControlWidth,
            fontSize: model.settings.fontSize,
            onDecrease: { model.change { $0.fontSize -= 1 } },
            onReset: { model.change { $0.fontSize = LettersDefaults.fontSize } },
            onIncrease: { model.change { $0.fontSize += 1 } }
        )
        .fixedSize()
    }

    private var maxLineWidthControl: some View {
        let isFull = model.settings.contentWidth == nil
        let label = model.settings.contentWidth.map { "\($0) ch" } ?? "Full"
        let fullStop = Double(LettersDefaults.maxContentWidth + LettersDefaults.contentWidthStep)
        let sliderValue = Binding<Double>(
            get: { model.settings.contentWidth.map(Double.init) ?? fullStop },
            set: { newValue in
                // Rounded here, because a slider with a step draws tick marks.
                let step = Double(LettersDefaults.contentWidthStep)
                let value = Int((newValue / step).rounded() * step)
                model.change { $0.contentWidth = value > LettersDefaults.maxContentWidth ? nil : value }
            }
        )

        return HStack(spacing: 10) {
            Button {
                model.change { $0.contentWidth = LettersDefaults.contentWidth }
            } label: {
                Text(label)
                    .monospacedDigit()
            }
            .buttonStyle(.borderless)
            .help("Reset to \(LettersDefaults.contentWidth) ch")
            .accessibilityLabel("Max Line Width, \(label)")
            // "Full" at the end of the slider shows it then.
            .opacity(isFull ? 0 : 1)
            .disabled(isFull)
            .accessibilityHidden(isFull)

            HStack(spacing: 8) {
                Slider(value: sliderValue, in: Double(LettersDefaults.minContentWidth)...fullStop) {
                    Text("Max Line Width")
                }
                .labelsHidden()
                .accessibilityValue(label)
                // Its own steps are too small to get past the rounding.
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                    let step = Double(LettersDefaults.contentWidthStep)
                    let value = sliderValue.wrappedValue + (press.key == .leftArrow ? -step : step)
                    sliderValue.wrappedValue = min(max(value, Double(LettersDefaults.minContentWidth)), fullStop)
                    return .handled
                }

                Button("Full") {
                    model.change { $0.contentWidth = nil }
                }
                .buttonStyle(.plain)
                .foregroundStyle(isFull ? .primary : .secondary)
                .help("Use the Full Window Width")
                .accessibilityLabel("Full Line Width")
            }
            .frame(width: Self.controlWidth)
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<LettersCore.Settings, Value>) -> Binding<Value> {
        Binding(
            get: { model.settings[keyPath: keyPath] },
            set: { newValue in model.change { $0[keyPath: keyPath] = newValue } }
        )
    }
}

/// A card for each theme, with its colors in the current mode.
private struct ThemePicker: View {
    private static let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    @Binding var selection: ColorTheme
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 14) {
            ForEach(ColorTheme.allCases, id: \.self) { theme in
                let isSelected = theme == selection
                Button { selection = theme } label: {
                    VStack(spacing: 8) {
                        card(theme.colors(isDark: colorScheme == .dark))
                            .overlay {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(Color.accentColor, lineWidth: 2)
                                        .padding(-4)
                                    if isFocused {
                                        RoundedRectangle(cornerRadius: 17, style: .continuous)
                                            .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                                            .padding(-7)
                                    }
                                }
                            }
                        Text(theme.label)
                            .font(.subheadline)
                            .fontWeight(isSelected ? .semibold : .regular)
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .fixedSize()
                    }
                    .frame(maxWidth: .infinity)
                    // Fades as one picture when pressed, or the dots show through each other.
                    .compositingGroup()
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityLabel(theme.label)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        // Room for the ring.
        .padding(.horizontal, 4)
        // One stop for Tab, like the segmented controls; the arrow keys choose.
        .focusable(interactions: .activate)
        .focused($isFocused)
        // The chosen card shows the focus.
        .focusEffectDisabled()
        .onMoveCommand { direction in
            switch direction {
            case .left: select(offset: -1)
            case .right: select(offset: 1)
            default: break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Theme")
    }

    private func select(offset: Int) {
        let themes = Array(ColorTheme.allCases)
        guard let index = themes.firstIndex(of: selection), themes.indices.contains(index + offset) else { return }
        selection = themes[index + offset]
    }

    private func card(_ colors: ThemeColors) -> some View {
        let background = Color(nsColor: Palette.srgb(colors.bg))
        return VStack(spacing: 6) {
            Text("Aa")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(Color(nsColor: Palette.srgb(colors.text.primary)))
            HStack(spacing: -3) {
                ForEach([colors.keyword, colors.string, colors.number, colors.type, colors.text.muted], id: \.self) { color in
                    Circle()
                        .fill(Color(nsColor: Palette.srgb(color)))
                        // Sets it apart from the one below.
                        .overlay(Circle().inset(by: -0.5).stroke(background, lineWidth: 1))
                        .frame(width: 13, height: 13)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 62)
        .background(background, in: Self.shape)
        .overlay(Self.shape.strokeBorder(.primary.opacity(0.12), lineWidth: 1))
    }
}

/// A native text field that keeps its text clear of the clear button, which SwiftUI's can't.
private struct CustomFontField: NSViewRepresentable {
    let model: SettingsModel
    let text: String

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.cell = ClearableFieldCell(textCell: "")
        field.isEditable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.placeholderString = "JetBrains Mono"
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("Custom Font")
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        if field.stringValue != text { field.stringValue = text }
    }

    private final class ClearableFieldCell: NSTextFieldCell {
        override func drawingRect(forBounds rect: NSRect) -> NSRect {
            var rect = super.drawingRect(forBounds: rect)
            rect.size.width -= 20
            return rect
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        private let model: SettingsModel
        init(_ model: SettingsModel) { self.model = model }

        func controlTextDidBeginEditing(_ notification: Notification) {
            model.isEditingCustomFont = true
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            model.customFontDraft = field.stringValue
            model.customFontDraftDidChange()
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            model.isEditingCustomFont = false
            model.commitCustomFont()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
            control.window?.makeFirstResponder(nil)
            return true
        }
    }
}

private struct FontSizeSegmentedControl: NSViewRepresentable {
    /// Leaves about as much space around the value as around the plus and minus.
    private static let buttonWidth: CGFloat = 36

    let width: CGFloat
    let fontSize: Int
    let onDecrease: () -> Void
    let onReset: () -> Void
    let onIncrease: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = 3
        control.trackingMode = .momentary
        control.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        control.setImage(NSImage(systemSymbolName: "minus", accessibilityDescription: "Decrease Font Size"), forSegment: 0)
        control.setImage(NSImage(systemSymbolName: "plus", accessibilityDescription: "Increase Font Size"), forSegment: 2)
        control.setToolTip("Decrease Font Size (⌘-)", forSegment: 0)
        control.setToolTip("Reset font size to \(LettersDefaults.fontSize) pt (⌘0)", forSegment: 1)
        control.setToolTip("Increase Font Size (⌘+)", forSegment: 2)
        control.setWidth(Self.buttonWidth, forSegment: 0)
        control.setWidth(width - 2 * Self.buttonWidth, forSegment: 1)
        control.setWidth(Self.buttonWidth, forSegment: 2)
        control.target = context.coordinator
        control.action = #selector(Coordinator.segmentClicked(_:))
        update(control)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        update(control)
    }

    private func update(_ control: NSSegmentedControl) {
        let label = "\(fontSize) pt"
        control.setLabel(label, forSegment: 1)
        control.setEnabled(fontSize > LettersDefaults.minFontSize, forSegment: 0)
        control.setEnabled(fontSize < LettersDefaults.maxFontSize, forSegment: 2)
        control.setAccessibilityLabel("Font Size, \(label)")
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: FontSizeSegmentedControl
        init(_ parent: FontSizeSegmentedControl) { self.parent = parent }

        @objc func segmentClicked(_ sender: NSSegmentedControl) {
            switch sender.selectedSegment {
            case 0: parent.onDecrease()
            case 1: parent.onReset()
            case 2: parent.onIncrease()
            default: break
            }
        }
    }
}
