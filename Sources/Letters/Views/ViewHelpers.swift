import Cocoa

extension NSView {
    /// Draws the view and all in it again, with the colors of another theme.
    func redraw() {
        needsDisplay = true
        subviews.forEach { $0.redraw() }
    }

    func fade(to alpha: CGFloat, duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            animator().alphaValue = alpha
        }
    }

    /// What the view shows next quickly fades in over what it shows now.
    func crossfade() {
        let transition = CATransition()
        transition.type = .fade
        transition.duration = 0.1
        layer?.add(transition, forKey: "crossfade")
    }

    /// Reports when the mouse enters and leaves the view. `.inVisibleRect` keeps the area in sync with the view, so it
    /// never needs replacing.
    func trackMouse(_ more: NSTrackingArea.Options = []) {
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: .zero, options: options.union(more), owner: self))
    }

    /// Constraints pinning all four edges to `other`, optionally inset equally on every side.
    func pinEdges(to other: NSView, inset: CGFloat = 0) -> [NSLayoutConstraint] {
        [
            topAnchor.constraint(equalTo: other.topAnchor, constant: inset),
            leadingAnchor.constraint(equalTo: other.leadingAnchor, constant: inset),
            trailingAnchor.constraint(equalTo: other.trailingAnchor, constant: -inset),
            bottomAnchor.constraint(equalTo: other.bottomAnchor, constant: -inset),
        ]
    }
}

extension NSBox {
    /// A plain colored area. Its color follows the appearance.
    convenience init(fill color: NSColor) {
        self.init()
        boxType = .custom
        borderWidth = 0
        fillColor = color
    }
}

extension NSPasteboard {
    /// Copies the text in place of what was there.
    @discardableResult
    func replaceContents(with text: String) -> Bool {
        clearContents()
        return setString(text, forType: .string)
    }
}

extension NSScrollView {
    /// Scrolls the clip view to these bounds, or as close as the content allows.
    func scroll(toConstrained bounds: NSRect) {
        contentView.scroll(to: contentView.constrainBoundsRect(bounds).origin)
        reflectScrolledClipView(contentView)
    }
}

extension NSAlert {
    /// The buttons' order decides the response, starting with `.alertFirstButtonReturn`.
    convenience init(_ title: String, _ text: String, buttons: [String] = []) {
        self.init()
        messageText = title
        informativeText = text
        for button in buttons { addButton(withTitle: button) }
    }

    /// As a sheet on a visible window, otherwise app-modal.
    func present(for window: NSWindow?) async -> NSApplication.ModalResponse {
        if let window, window.isVisible {
            return await beginSheetModal(for: window)
        }
        return runModal()
    }
}

/// A flat table row: a soft fill for the selection and a fainter one on hover.
class HoverRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("row")
    var isHoverable = true
    private var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        trackMouse()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var selectionColor: NSColor { Palette.tabTrack }
    func highlightPath() -> NSBezierPath { NSBezierPath(rect: bounds) }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
    }

    override func mouseEntered(with event: NSEvent) { isHovered = isHoverable }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override func drawBackground(in dirtyRect: NSRect) {
        if isHovered && !isSelected { fill(Palette.tabHover) }
    }

    override func drawSelection(in dirtyRect: NSRect) { fill(selectionColor) }

    private func fill(_ color: NSColor) {
        color.setFill()
        highlightPath().fill()
    }
}
