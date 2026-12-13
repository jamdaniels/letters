import Cocoa
import LettersCore

final class StatusBarView: NSView {
    static let barHeight: CGFloat = 38

    var onSettingsToggle: ((NSView) -> Void)?

    private let statsLabel = NSTextField(labelWithString: "")
    private lazy var settingsButton = NSButton.makeSymbolButton(
        symbolName: "gearshape",
        pointSize: 13,
        tooltip: "Settings (⌘,)",
        glass: true,
        target: self,
        action: #selector(settingsButtonClicked)
    )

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

        settingsButton.contentTintColor = Palette.textMuted
        addSubview(settingsButton)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: StatusBarView.barHeight),

            statsLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            statsLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statsLabel.trailingAnchor.constraint(lessThanOrEqualTo: settingsButton.leadingAnchor, constant: -8),

            settingsButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            settingsButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            settingsButton.widthAnchor.constraint(equalToConstant: 28),
            settingsButton.heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    @objc private func settingsButtonClicked() {
        onSettingsToggle?(settingsButton)
    }

    /// Without statistics (not counted yet) the counts show as dashes.
    func update(stats: TextStats?, fontSize: Int) {
        let words = stats.map { "\($0.words)" } ?? "–"
        let characters = stats.map { "\($0.characters)" } ?? "–"
        let text = "\(words) words · \(characters) characters · \(fontSize) pt"
        if statsLabel.stringValue != text {
            statsLabel.stringValue = text
        }
    }
}
