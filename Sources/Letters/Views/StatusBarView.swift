import Cocoa
import LettersCore

final class StatusBarView: NSView {
    static let barHeight: CGFloat = 38

    var onCopyAll: (() -> Void)?
    var onReadingToggle: (() -> Void)?
    var onSettingsToggle: (() -> Void)?

    private let statsLabel = NSTextField(labelWithString: "")
    /// Separate from the stats so only the time shows the full date on hover.
    private let editedLabel = NSTextField(labelWithString: "")
    private var editedAt: Date?
    private var dayObserver: (any NSObjectProtocol)?
    private var copiedTask: Task<Void, Never>?
    private lazy var copyButton: FlatButton = {
        let button = FlatButton(
            symbolName: "doc.on.doc",
            pointSize: 11.5,
            tooltip: "Copy All (⇧⌘C)",
            diameter: 28,
            target: self,
            action: #selector(copyButtonClicked)
        )
        button.style = .plain
        return button
    }()
    private lazy var readingButton: FlatButton = {
        let button = FlatButton(
            symbolName: "square.and.pencil",
            pointSize: 12,
            tooltip: "Edit (⌘E)",
            diameter: 28,
            target: self,
            action: #selector(readingButtonClicked)
        )
        button.style = .plain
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
        button.style = .plain
        return button
    }()

    /// Room for the statistics beside an open sidebar's edge; nil without one. They keep their size while the sidebar
    /// slides past them.
    var sidebarWidth: CGFloat? {
        didSet {
            sidebarConstraint.constant = max(sidebarWidth ?? 0, LettersDefaults.minSidebarWidth) - 10
            sidebarConstraint.isActive = sidebarWidth != nil
        }
    }
    private lazy var sidebarConstraint = editedLabel.trailingAnchor.constraint(lessThanOrEqualTo: leadingAnchor)

    /// Hides the sidebar's line while it slides past the text. Off for a glass sidebar, which it would cover.
    var hasBacking: Bool {
        get { !backing.isHidden }
        set { backing.isHidden = !newValue }
    }
    private let backing = NSBox()

    var settingsAnchorView: NSView { settingsButton }

    var canCopy: Bool {
        get { copyButton.isEnabled }
        set { copyButton.isEnabled = newValue }
    }

    /// Whether the tab is shown for reading; nil when it can only be edited.
    var isReading: Bool? {
        didSet {
            readingButton.isHidden = isReading == nil
            guard isReading != oldValue, let isReading else { return }
            let label = isReading ? "Edit (⌘E)" : "Read (⌘E)"
            readingButton.image = .symbol(isReading ? "square.and.pencil" : "book", pointSize: 12, weight: .medium, label: label)
            readingButton.toolTip = label
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false

        backing.translatesAutoresizingMaskIntoConstraints = false
        backing.boxType = .custom
        backing.borderWidth = 0
        backing.fillColor = Palette.bg
        addSubview(backing)

        statsLabel.translatesAutoresizingMaskIntoConstraints = false
        statsLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        statsLabel.textColor = Palette.textMuted
        statsLabel.lineBreakMode = .byTruncatingTail
        addSubview(statsLabel)

        editedLabel.translatesAutoresizingMaskIntoConstraints = false
        editedLabel.font = statsLabel.font
        editedLabel.textColor = Palette.textMuted
        editedLabel.lineBreakMode = .byTruncatingTail
        editedLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(editedLabel)

        // "Today" becomes "Yesterday" at midnight without an edit.
        dayObserver = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateEditedLabel() }
        }

        readingButton.isHidden = true
        addSubview(readingButton)
        addSubview(copyButton)
        addSubview(settingsButton)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: StatusBarView.barHeight),

            backing.leadingAnchor.constraint(equalTo: leadingAnchor),
            backing.trailingAnchor.constraint(equalTo: editedLabel.trailingAnchor, constant: 8),
            backing.topAnchor.constraint(equalTo: topAnchor),
            backing.bottomAnchor.constraint(equalTo: bottomAnchor),

            statsLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            statsLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            editedLabel.leadingAnchor.constraint(equalTo: statsLabel.trailingAnchor),
            editedLabel.firstBaselineAnchor.constraint(equalTo: statsLabel.firstBaselineAnchor),
            editedLabel.trailingAnchor.constraint(lessThanOrEqualTo: readingButton.leadingAnchor, constant: -8),

            readingButton.trailingAnchor.constraint(equalTo: copyButton.leadingAnchor, constant: -2),
            readingButton.centerYAnchor.constraint(equalTo: centerYAnchor),

            copyButton.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -2),
            copyButton.centerYAnchor.constraint(equalTo: centerYAnchor),

            settingsButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            settingsButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @objc private func copyButtonClicked() {
        onCopyAll?()
    }

    @objc private func readingButtonClicked() {
        onReadingToggle?()
    }

    /// Shows a checkmark on the copy button for two seconds.
    func showCopied() {
        copiedTask?.cancel()
        setCopyIcon("checkmark", label: "Copied")
        copiedTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.resetCopied()
        }
    }

    func resetCopied() {
        copiedTask?.cancel()
        copiedTask = nil
        setCopyIcon("doc.on.doc", label: "Copy All (⇧⌘C)")
    }

    private func setCopyIcon(_ symbolName: String, label: String) {
        copyButton.image = .symbol(symbolName, pointSize: 11.5, weight: .medium, label: label)
        copyButton.toolTip = label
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
        if calendar.isDate(date, inSameDayAs: now) { return timeFormatter.string(from: date) }
        let startOfToday = calendar.startOfDay(for: now)
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday \(timeFormatter.string(from: date))"
        }
        if let weekAgo = calendar.date(byAdding: .day, value: -6, to: startOfToday), date >= weekAgo, date < now {
            return weekdayFormatter.string(from: date)
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) { return dateFormatter.string(from: date) }
        return yearFormatter.string(from: date)
    }

    /// Without statistics (not counted yet) the word count shows as a dash.
    func update(stats: TextStats?, editedAt: Date?) {
        let words = stats.map { "\($0.words)" } ?? "–"
        update(text: "\(words) \(stats?.words == 1 ? "word" : "words")", editedAt: editedAt)
    }

    /// Size of an image in pixels; a dash if it can't be shown.
    func update(imageSize: NSSize?, editedAt: Date?) {
        update(text: imageSize.map { "\(Int($0.width)) × \(Int($0.height))" } ?? "–", editedAt: editedAt)
    }

    private func update(text: String, editedAt: Date?) {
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
        let toolTip = editedAt.map { "Edited \(StatusBarView.fullFormatter.string(from: $0))" }
        if editedLabel.toolTip != toolTip {
            editedLabel.toolTip = toolTip
        }
    }
}
