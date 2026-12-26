import Cocoa

/// Copies a code block. Its own background keeps it readable above long lines.
final class CodeCopyButton: NSView {
    static let diameter: CGFloat = 28
    var onCopy: (() -> Bool)?

    private var copiedTask: Task<Void, Never>?
    private lazy var button: FlatButton = {
        let button = FlatButton(symbolName: "doc.on.doc", pointSize: 11.5, tooltip: "Copy Code", diameter: Self.diameter, target: self, action: #selector(copyCode))
        button.style = .plain
        return button
    }()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter))
        addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: centerXAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds)
        for color in [Palette.bg, Palette.codeFill] {
            color.setFill()
            circle.fill()
        }
    }

    /// Shows a checkmark for two seconds.
    @objc private func copyCode() {
        guard onCopy?() == true else { return }
        copiedTask?.cancel()
        button.crossfade()
        setIcon("checkmark", label: "Copied")
        copiedTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.button.crossfade()
            self?.reset()
        }
    }

    func reset() {
        guard copiedTask != nil else { return }
        copiedTask?.cancel()
        copiedTask = nil
        setIcon("doc.on.doc", label: "Copy Code")
    }

    private func setIcon(_ symbolName: String, label: String) {
        button.image = .symbol(symbolName, pointSize: 11.5, weight: .medium, label: label)
        button.toolTip = label
    }
}
