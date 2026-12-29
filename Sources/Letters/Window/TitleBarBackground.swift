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
        let (tint, line) = (NSBox(fill: Palette.glassTint), NSBox(fill: Palette.hairline))
        for box in [tint, line] {
            box.translatesAutoresizingMaskIntoConstraints = false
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
        didSet { if isShown != oldValue { fade(to: isShown ? 1 : 0, duration: 0.2) } }
    }
}

/// Takes the mouse in the title bar's empty parts, where it would reach the content below. Only there: the toolbar's items
/// lie above it.
final class TitleBarMouseArea: NSView {
    var onScroll: ((NSEvent) -> Void)?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// Like the title bar itself, which can't be asked: it passes clicks it doesn't use on to the view below, this one.
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        guard event.clickCount == 2 else { return window.performDrag(with: event) }
        // Set in System Settings > Desktop & Dock.
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "None": break
        case "Minimize": window.performMiniaturize(nil)
        default: window.performZoom(nil)
        }
    }

    override func scrollWheel(with event: NSEvent) { onScroll?(event) }
}
