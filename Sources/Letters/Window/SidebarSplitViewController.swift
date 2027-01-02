import Cocoa

/// The sidebar and the text beside it. The divider itself is invisible: `dividerView` draws and drags it.
final class SidebarSplitViewController: NSSplitViewController {
    /// To be placed above the split view, over the window's full height.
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
    /// Where the line beside the sidebar is drawn.
    var edgeX: CGFloat { sidebarWidth > 0 ? sidebarWidth + SidebarDividerView.lineX : 0 }
    /// Keeps the text out of the strip that drags the divider: a text view would show its own cursor there, even under
    /// another view. Slides in with the sidebar and is 0 without one.
    var contentInset: CGFloat { min(SidebarDividerView.width - splitView.dividerThickness, sidebarWidth) }

    /// Like `contentInset`, but only up to the line. For images and pages, which don't mind the strip over them:
    /// WebKit leaves the cursor alone in the strip's cursor rect.
    var edgeInset: CGFloat { sidebarWidth > 0 ? SidebarDividerView.lineX + 1 - splitView.dividerThickness : 0 }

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

/// A hairline over the window's full height, stronger under the mouse. The strip around it takes the mouse.
final class SidebarDividerView: NSView {
    static let width: CGFloat = 11
    static let lineX: CGFloat = (width - 1) / 2

    fileprivate weak var splitView: NSSplitView?

    private var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        trackMouse([.mouseMoved, .cursorUpdate, .enabledDuringMouseDrag])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Only below the title bar.
    private var dragRect: NSRect {
        guard let splitView else { return .zero }
        return bounds.intersection(NSRect(x: 0, y: convert(splitView.bounds, from: splitView).minY, width: bounds.width, height: splitView.bounds.height))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        !isHidden && dragRect.contains(convert(point, from: superview)) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        splitView?.mouseDown(with: event)
        // The split view tracks the drag itself, and the mouse may have left the strip meanwhile.
        updateHover()
    }

    /// The strip moved, maybe away from the mouse, which doesn't always count as leaving it.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if isHovered { updateHover() }
    }

    override func resetCursorRects() {
        addCursorRect(dragRect, cursor: .columnResize)
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor() }
    override func mouseMoved(with event: NSEvent) { updateCursor() }
    override func mouseEntered(with event: NSEvent) { updateCursor() }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    /// Asks for the mouse's current place: events from during a drag arrive after it, when the strip is somewhere else.
    private func updateHover() {
        guard let window else { return isHovered = false }
        isHovered = dragRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    private func updateCursor() {
        updateHover()
        if isHovered { NSCursor.columnResize.set() }
    }

    override func draw(_ dirtyRect: NSRect) {
        (isHovered ? Palette.hairlineHover : Palette.hairline).setFill()
        NSRect(x: Self.lineX, y: 0, width: 1, height: bounds.height).fill()
    }
}
