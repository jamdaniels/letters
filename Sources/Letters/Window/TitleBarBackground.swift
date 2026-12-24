import Cocoa

/// Blurs the content that scrolls below the title bar while the mouse is over it. Otherwise the title bar is clear.
final class TitleBarBackground: NSVisualEffectView {
    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        material = .headerView
        blendingMode = .withinWindow
        state = .active
        alphaValue = 0
        let (tint, line) = (NSBox(), NSBox())
        for (box, color) in [(tint, Palette.glassTint), (line, Palette.hairline)] {
            box.translatesAutoresizingMaskIntoConstraints = false
            box.boxType = .custom
            box.borderWidth = 0
            box.fillColor = color
            addSubview(box)
        }
        NSLayoutConstraint.activate([
            tint.topAnchor.constraint(equalTo: topAnchor),
            tint.leadingAnchor.constraint(equalTo: leadingAnchor),
            tint.trailingAnchor.constraint(equalTo: trailingAnchor),
            tint.bottomAnchor.constraint(equalTo: bottomAnchor),

            line.heightAnchor.constraint(equalToConstant: 1),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// A page below would show its own cursor. WebKit leaves it alone in cursor rects.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    var isShown = false {
        didSet {
            guard isShown != oldValue else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                animator().alphaValue = isShown ? 1 : 0
            }
        }
    }
}
