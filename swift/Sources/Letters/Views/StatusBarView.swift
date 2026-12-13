import Cocoa
import LettersCore

final class StatusBarView: NSView {
    static let barHeight: CGFloat = 38

    var onSettingsToggle: (() -> Void)?

    private let statsLabel = NSTextField(labelWithString: "")
    /// Separate from the stats so only the time shows the full date on hover.
    private let editedLabel = NSTextField(labelWithString: "")
    private var editedAt: Date?
    private var dayObserver: (any NSObjectProtocol)?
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

        addSubview(settingsButton)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: StatusBarView.barHeight),

            statsLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            statsLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            editedLabel.leadingAnchor.constraint(equalTo: statsLabel.trailingAnchor),
            editedLabel.firstBaselineAnchor.constraint(equalTo: statsLabel.firstBaselineAnchor),
            editedLabel.trailingAnchor.constraint(lessThanOrEqualTo: settingsButton.leadingAnchor, constant: -8),

            settingsButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            settingsButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @objc private func settingsButtonClicked() {
        onSettingsToggle?()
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

    /// Without statistics (not counted yet) the word count shows as a dash.
    func update(stats: TextStats?, editedAt: Date?) {
        let words = stats.map { "\($0.words)" } ?? "–"
        let text = "\(words) words"
        if statsLabel.stringValue != text {
            statsLabel.stringValue = text
        }
        self.editedAt = editedAt
        updateEditedLabel()
    }

    private func updateEditedLabel() {
        let text = editedAt.map { " · \(StatusBarView.compactEditTime($0))" } ?? ""
        if editedLabel.stringValue != text {
            editedLabel.stringValue = text
        }
        editedLabel.toolTip = editedAt.map { "Edited \(StatusBarView.fullFormatter.string(from: $0))" }
    }
}
