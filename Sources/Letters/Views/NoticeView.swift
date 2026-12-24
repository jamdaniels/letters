import Cocoa

/// A short message on glass, such as "Copied", that goes away by itself. It lets the mouse through.
final class NoticeView: NSGlassEffectView {
    private let label = NSTextField(labelWithString: "")
    private var hideTask: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        cornerRadius = GlassButton.height / 2
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = Palette.text
        let content = NSView()
        content.addSubview(label)
        contentView = content
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: GlassButton.height),
            widthAnchor.constraint(equalTo: label.widthAnchor, constant: 28),
            label.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ message: String) {
        hideTask?.cancel()
        label.stringValue = message
        isHidden = false
        fade(to: 1)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: message,
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.fade(to: 0)
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.isHidden = true
        }
    }

    func hide() {
        hideTask?.cancel()
        isHidden = true
        alphaValue = 0
    }

    private func fade(to alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            animator().alphaValue = alpha
        }
    }
}
