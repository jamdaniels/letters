import Cocoa
import LettersCore

@MainActor
protocol FindBarViewDelegate: AnyObject {
    func findBarDidChangeQuery(_ query: String)
    func findBarDidRequestNext()
    func findBarDidRequestPrevious()
    func findBarDidRequestClose()
}

/// Inline find bar, hosted in a bottom titlebar accessory so the editor's content insets adjust automatically.
final class FindBarView: NSView, NSSearchFieldDelegate {
    static let height: CGFloat = 40

    weak var delegate: FindBarViewDelegate?

    private let searchField = NSSearchField()
    private let counterLabel = NSTextField(labelWithString: "")
    private let navControl = NSSegmentedControl()
    private lazy var doneButton: NSButton = {
        let button = NSButton(title: "Done", target: self, action: #selector(closeClicked))
        button.translatesAutoresizingMaskIntoConstraints = false
        button.bezelStyle = .glass
        button.controlSize = .regular
        button.toolTip = "Close Find (Esc)"
        return button
    }()

    var query: String {
        get { searchField.stringValue }
        set { searchField.stringValue = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: max(frameRect.width, 480), height: FindBarView.height))
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func setupViews() {
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.placeholderString = "Find"
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.delegate = self
        addSubview(searchField)

        counterLabel.translatesAutoresizingMaskIntoConstraints = false
        counterLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        counterLabel.textColor = .secondaryLabelColor
        counterLabel.alignment = .right
        counterLabel.setContentHuggingPriority(.required, for: .horizontal)
        counterLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(counterLabel)

        navControl.translatesAutoresizingMaskIntoConstraints = false
        navControl.segmentCount = 2
        navControl.trackingMode = .momentary
        navControl.segmentStyle = .automatic
        navControl.setImage(.symbol("chevron.left", pointSize: 11, weight: .medium, label: "Previous"), forSegment: 0)
        navControl.setImage(.symbol("chevron.right", pointSize: 11, weight: .medium, label: "Next"), forSegment: 1)
        navControl.setToolTip("Previous Match (⇧↩ / ⇧⌘G)", forSegment: 0)
        navControl.setToolTip("Next Match (↩ / ⌘G)", forSegment: 1)
        navControl.target = self
        navControl.action = #selector(navClicked)
        addSubview(navControl)

        addSubview(doneButton)

        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            searchField.centerYAnchor.constraint(equalTo: centerYAnchor),
            searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            searchField.trailingAnchor.constraint(lessThanOrEqualTo: counterLabel.leadingAnchor, constant: -10),

            counterLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            counterLabel.trailingAnchor.constraint(equalTo: navControl.leadingAnchor, constant: -10),

            navControl.centerYAnchor.constraint(equalTo: centerYAnchor),
            navControl.trailingAnchor.constraint(equalTo: doneButton.leadingAnchor, constant: -8),

            doneButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            doneButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])
        let preferredWidth = searchField.widthAnchor.constraint(equalToConstant: 340)
        preferredWidth.priority = .defaultLow
        preferredWidth.isActive = true

        update(result: .empty)
    }

    func focusField() {
        window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectAll(nil)
    }

    var isFieldFocused: Bool {
        guard let editor = searchField.currentEditor() else { return false }
        return window?.firstResponder === editor
    }

    func update(result: FindResult) {
        counterLabel.stringValue = result.counterLabel
        let hasMatches = !result.matches.isEmpty
        navControl.setEnabled(hasMatches, forSegment: 0)
        navControl.setEnabled(hasMatches, forSegment: 1)
        counterLabel.textColor = (!result.query.isEmpty && !hasMatches) ? Palette.dangerText : .secondaryLabelColor
    }

    @objc private func navClicked() {
        if navControl.selectedSegment == 0 {
            delegate?.findBarDidRequestPrevious()
        } else {
            delegate?.findBarDidRequestNext()
        }
    }

    @objc private func closeClicked() { delegate?.findBarDidRequestClose() }

    // MARK: NSSearchFieldDelegate

    // Escape while a Find bar button has focus; NSWindow would swallow it.
    override func cancelOperation(_ sender: Any?) {
        delegate?.findBarDidRequestClose()
    }

    func controlTextDidChange(_ obj: Notification) {
        delegate?.findBarDidChangeQuery(searchField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                delegate?.findBarDidRequestPrevious()
            } else {
                delegate?.findBarDidRequestNext()
            }
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            delegate?.findBarDidRequestClose()
            return true
        }
        return false
    }
}
