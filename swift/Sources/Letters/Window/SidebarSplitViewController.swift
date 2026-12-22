import Cocoa

/// The sidebar and the text beside it. The divider itself is invisible: `dividerView` draws and drags it.
final class SidebarSplitViewController: NSSplitViewController {
    /// To be placed above everything else in the window, over its full height.
    let dividerView = SidebarDividerView()

    /// Called whenever `sidebarWidth` changes, also while the sidebar slides in or out.
    var onSidebarWidthChange: (() -> Void)?

    init() {
        super.init(nibName: nil, bundle: nil)
        let splitView = SidebarSplitView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.onLayout = { [weak self] in self?.placeDivider() }
        self.splitView = splitView
        dividerView.splitView = splitView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The sidebar's visible width, 0 while it is hidden.
    private(set) var sidebarWidth: CGFloat = 0
    /// Where the text beside the sidebar starts.
    var contentMinX: CGFloat { sidebarWidth > 0 ? sidebarWidth + splitView.dividerThickness + contentInset : 0 }
    /// Keeps the text out of the strip that drags the divider: a text view would show its own cursor there, even under
    /// another view. Slides in with the sidebar and is 0 without one.
    var contentInset: CGFloat { min(SidebarDividerView.width - splitView.dividerThickness, sidebarWidth) }

    private func placeDivider() {
        guard let sidebar = splitView.arrangedSubviews.first, let container = dividerView.superview else { return }
        let width = splitView.isSubviewCollapsed(sidebar) ? 0 : max(0, sidebar.frame.maxX)
        dividerView.isHidden = width == 0
        dividerView.frame = NSRect(x: width, y: 0, width: SidebarDividerView.width, height: container.bounds.height)
        guard width != sidebarWidth else { return }
        sidebarWidth = width
        onSidebarWidthChange?()
    }

    override func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        guard !splitViewItems[dividerIndex].isCollapsed else { return .zero }
        return NSRect(x: drawnRect.minX, y: drawnRect.minY, width: SidebarDividerView.width, height: drawnRect.height)
    }
}

private final class SidebarSplitView: NSSplitView {
    var onLayout: (() -> Void)?

    override var dividerColor: NSColor { .clear }

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// A hairline over the window's full height with a small grip in the middle. The strip around it takes the mouse.
final class SidebarDividerView: NSView {
    static let width: CGFloat = 11
    private static let gripSize = NSSize(width: 5, height: 36)

    fileprivate weak var splitView: NSSplitView?

    private var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect, .enabledDuringMouseDrag],
            owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Only between the title bar and the status bar.
    private var dragRect: NSRect {
        guard let splitView else { return .zero }
        return bounds.intersection(NSRect(x: 0, y: convert(splitView.bounds, from: splitView).minY, width: bounds.width, height: splitView.bounds.height))
    }

    private func isInDragRect(_ event: NSEvent) -> Bool {
        dragRect.contains(convert(event.locationInWindow, from: nil))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        !isHidden && dragRect.contains(convert(point, from: superview)) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        splitView?.mouseDown(with: event)
    }

    override func resetCursorRects() {
        addCursorRect(dragRect, cursor: .columnResize)
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(event) }
    override func mouseMoved(with event: NSEvent) { updateCursor(event) }
    override func mouseEntered(with event: NSEvent) { updateCursor(event) }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    private func updateCursor(_ event: NSEvent) {
        isHovered = isInDragRect(event)
        if isHovered { NSCursor.columnResize.set() }
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.hairline.setFill()
        NSRect(x: (bounds.width - 1) / 2, y: 0, width: 1, height: bounds.height).fill()

        let grip = NSRect(
            x: bounds.midX - Self.gripSize.width / 2, y: (dragRect.midY - Self.gripSize.height / 2).rounded(),
            width: Self.gripSize.width, height: Self.gripSize.height
        )
        let path = NSBezierPath(roundedRect: grip, xRadius: Self.gripSize.width / 2, yRadius: Self.gripSize.width / 2)
        // Opaque, so the line doesn't show through.
        Palette.bg.setFill()
        path.fill()
        (isHovered ? Palette.gripHover : Palette.grip).setFill()
        path.fill()
    }
}
