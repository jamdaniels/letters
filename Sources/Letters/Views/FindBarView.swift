import Cocoa
import LettersCore

@MainActor
protocol FindBarViewDelegate: AnyObject {
    func findBarDidChangeQuery(_ query: String)
    func findBarDidRequestNext()
    func findBarDidRequestPrevious()
    func findBarDidRequestClose()
}

/// Inline find bar above the text.
final class FindBarView: NSView, NSSearchFieldDelegate {
    static let height: CGFloat = 40

    weak var delegate: FindBarViewDelegate?

    private let searchField = NSSearchField()
    private let counterLabel = NSTextField(labelWithString: "")
    private let navControl = NSSegmentedControl()
    private lazy var doneButton = FlatButton(
        title: "Done",
        height: 24,
        tooltip: "Close Find (Esc)",
        target: self,
        action: #selector(closeClicked)
    )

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
            heightAnchor.constraint(equalToConstant: FindBarView.height),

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

    var isFieldFocused: Bool { searchField.isBeingEdited }

    func update(result: FindResult) {
        counterLabel.stringValue = result.counterLabel
        let hasMatches = !result.matches.isEmpty
        navControl.setEnabled(hasMatches, forSegment: 0)
        navControl.setEnabled(hasMatches, forSegment: 1)
        counterLabel.textColor = (!result.query.isEmpty && !hasMatches) ? Palette.dangerText : .secondaryLabelColor
    }

    /// For a page, whose matches aren't counted.
    func update(isFound: Bool) {
        counterLabel.stringValue = isFound ? "" : "0 matches"
        for segment in 0...1 { navControl.setEnabled(isFound, forSegment: segment) }
        counterLabel.textColor = Palette.dangerText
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
