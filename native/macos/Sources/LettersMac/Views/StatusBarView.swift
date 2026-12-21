import Cocoa

final class StatusBarView: NSView {
    static let barHeight: CGFloat = 38

    var onCopyAllRequested: (() -> Void)?
    var onSettingsRequested: ((NSView) -> Void)?

    private static let copyImage = NSImage.symbol("doc.on.doc", pointSize: 12.5, weight: .medium, label: "Copy all")
    private static let copiedImage = NSImage.symbol("checkmark", pointSize: 12.5, weight: .medium, label: "Copied")

    private let statsLabel = NSTextField(labelWithString: "")
    /// Separate from the stats so only the time shows the full date on hover.
    private let editedLabel = NSTextField(labelWithString: "")
    private var editedAt: Date?
    private var isCopyFeedbackVisible = false
    nonisolated(unsafe) private var dayObserver: (any NSObjectProtocol)?

    private lazy var copyButton: FlatButton = {
        let button = FlatButton(
            symbolName: "doc.on.doc",
            pointSize: 12.5,
            tooltip: "Copy all (⇧⌘C)",
            diameter: 28,
            target: self,
            action: #selector(copyButtonClicked)
        )
        button.isGhost = true
        button.isEnabled = false
        button.setAccessibilityLabel("Copy all")
        return button
    }()

    private lazy var settingsButton: FlatButton = {
        let button = FlatButton(
            symbolName: "gearshape",
            pointSize: 13,
            tooltip: "Settings (⌘,)",
            diameter: 28,
            target: self,
            action: #selector(settingsButtonClicked)
        )
        button.isGhost = true
        return button
    }()

    var settingsAnchorView: NSView { settingsButton }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit {
        if let dayObserver {
            NotificationCenter.default.removeObserver(dayObserver)
        }
    }

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false

        statsLabel.translatesAutoresizingMaskIntoConstraints = false
        statsLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        statsLabel.textColor = Palette.textMuted
        statsLabel.lineBreakMode = .byTruncatingTail
        addSubview(statsLabel)

        editedLabel.translatesAutoresizingMaskIntoConstraints = false
        editedLabel.font = statsLabel.font
        editedLabel.textColor = Palette.textMuted
        editedLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(editedLabel)

        // "Today" becomes "Yesterday" at midnight without an edit.
        dayObserver = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateEditedLabel() }
        }

        addSubview(copyButton)
        addSubview(settingsButton)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: StatusBarView.barHeight),

            statsLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            statsLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            editedLabel.leadingAnchor.constraint(equalTo: statsLabel.trailingAnchor),
            editedLabel.firstBaselineAnchor.constraint(equalTo: statsLabel.firstBaselineAnchor),
            editedLabel.trailingAnchor.constraint(lessThanOrEqualTo: copyButton.leadingAnchor, constant: -8),

            copyButton.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -2),
            copyButton.centerYAnchor.constraint(equalTo: centerYAnchor),

            settingsButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            settingsButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @objc private func copyButtonClicked() {
        onCopyAllRequested?()
    }

    @objc private func settingsButtonClicked() {
        onSettingsRequested?(settingsButton)
    }

    private static func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    private static let timeFormatter = formatter("jmm")
    private static let weekdayFormatter = formatter("EEE jmm")
    private static let dateFormatter = formatter("MMMd")
    private static let yearFormatter = formatter("yMMMd")
    private static let fullFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        formatter.timeStyle = .short
        return formatter
    }()

    /// Compact edit time: "14:02" today, "Yesterday 14:02", "Mon 14:02" within a week, then "Dec 3" ("Dec 3, 2025").
    static func compactEditTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) { return timeFormatter.string(from: date) }
        if calendar.isDateInYesterday(date) { return "Yesterday \(timeFormatter.string(from: date))" }
        let startOfToday = calendar.startOfDay(for: now)
        if let weekAgo = calendar.date(byAdding: .day, value: -6, to: startOfToday), date >= weekAgo, date < now {
            return weekdayFormatter.string(from: date)
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) { return dateFormatter.string(from: date) }
        return yearFormatter.string(from: date)
    }

    /// Without a count (not computed yet) the word count shows as a dash.
    func update(words: Int?, editedAt: Date?) {
        let countText = words.map { "\($0)" } ?? "–"
        let text = "\(countText) \(words == 1 ? "word" : "words")"
        if statsLabel.stringValue != text {
            statsLabel.stringValue = text
        }
        self.editedAt = editedAt
        updateEditedLabel()
    }

    func updateCopyButton(hasContent: Bool, copied: Bool) {
        if copyButton.isEnabled != hasContent {
            copyButton.isEnabled = hasContent
        }
        guard isCopyFeedbackVisible != copied else { return }
        isCopyFeedbackVisible = copied
        if copied {
            copyButton.image = Self.copiedImage
            copyButton.contentTintColor = Palette.text
            copyButton.toolTip = "Copied"
            copyButton.setAccessibilityLabel("Copied")
        } else {
            copyButton.image = Self.copyImage
            copyButton.contentTintColor = Palette.textSecondary
            copyButton.toolTip = "Copy all (⇧⌘C)"
            copyButton.setAccessibilityLabel("Copy all")
        }
    }

    private func updateEditedLabel() {
        let text = editedAt.map { " · \(StatusBarView.compactEditTime($0))" } ?? ""
        if editedLabel.stringValue != text {
            editedLabel.stringValue = text
        }
        let toolTip = editedAt.map { "Edited \(StatusBarView.fullFormatter.string(from: $0))" }
        if editedLabel.toolTip != toolTip {
            editedLabel.toolTip = toolTip
        }
    }
}
