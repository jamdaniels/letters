import Cocoa
import LettersCore

/// Shows the image of a tab in the middle of the window's scroll view: in its own size, or smaller to fit. Zoomed in, it
/// scrolls by itself.
final class ImageDocumentView: NSScrollView, Zoomable {
    private static let margin: CGFloat = 24

    /// Height of the title bar, which covers the top of the view.
    var topInset: CGFloat = 0 {
        didSet { if topInset != oldValue { needsLayout = true } }
    }

    var onZoom: (() -> Void)?

    private let imageView = NSImageView()
    private let messageLabel = NSTextField(labelWithString: DocumentError.unreadableImage.localizedDescription)
    private var shown: (path: String?, version: FileVersion?)?
    private var lastZoom: CGFloat = 0
    /// Kept, because an image can be shown before the view has its size.
    private var isInDefaultSize = true

    init() {
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        contentView = CenteringClipView()
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true

        imageView.imageScaling = .scaleAxesIndependently  // the view has the size of the image
        imageView.animates = true
        imageView.unregisterDraggedTypes()  // dropped files open, like anywhere in the window
        documentView = imageView
        messageLabel.textColor = Palette.textMuted
        messageLabel.alignment = .center
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.maximumNumberOfLines = 0
        messageLabel.isHidden = true
        addSubview(messageLabel)
        trackMouse([.mouseMoved, .cursorUpdate])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Overlay scrollers, like in `EditorScrollView`: others would take space from the image.
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    /// Takes the focus from the text shown before, so that keys don't reach the sidebar or nothing at all.
    override var acceptsFirstResponder: Bool { true }

    var hasImage: Bool { imageView.image != nil }

    /// Reads the image again only if the file is another one or changed.
    func show(_ tab: TabRecord) {
        if let shown, shown == (tab.filePath, tab.diskVersion) { return }
        if shown?.path != tab.filePath { isInDefaultSize = true }
        shown = (tab.filePath, tab.diskVersion)
        let isTooLarge = tab.fileURL.map(DiskFileIO.isTooLargeToShow) == true
        messageLabel.stringValue = (isTooLarge ? DocumentError.hugeImage : .unreadableImage).localizedDescription
        let image = isTooLarge ? nil : tab.fileURL.flatMap(NSImage.init(contentsOf:))
        imageView.image = image
        imageView.setAccessibilityLabel(tab.title)
        messageLabel.isHidden = image != nil
        fit()
    }

    /// Frees the image while a text is shown.
    func clear() {
        shown = nil
        imageView.image = nil
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        let area = area
        let height = messageLabel.sizeThatFits(area.size).height
        messageLabel.frame = NSRect(x: area.minX, y: (area.midY - height / 2).rounded(), width: area.width, height: height)
        fit()
    }

    /// Where the image is in its default size: below the title bar, with space around.
    private var area: NSRect {
        var area = bounds
        area.size.height = max(0, area.height - topInset)
        if isFlipped { area.origin.y += topInset }
        return area.insetBy(dx: min(Self.margin, area.width / 2), dy: min(Self.margin, area.height / 2))
    }

    /// Adapts the default size to the image and the window. An image in its default size stays in it.
    private func fit() {
        guard let size = imageView.image?.size, size.width > 0, size.height > 0, area.width > 0, area.height > 0 else {
            if imageView.image == nil {
                imageView.setFrameSize(.zero)
                minMagnification = 1
                maxMagnification = 1
                if magnification != 1 { magnification = 1 }
                onZoom?()
            }
            return
        }
        if imageView.frame.size != size { imageView.setFrameSize(size) }
        let fitting = min(1, area.width / size.width, area.height / size.height)
        // Ten times as large, like an SVG, and huge images at least at twice their own size.
        maxMagnification = max(fitting * 10, 2)
        minMagnification = fitting
        let zoom = isInDefaultSize ? minMagnification : clamped(magnification)
        isInDefaultSize = zoom == minMagnification
        updateInsets(for: zoom)
        if magnification != zoom { magnification = zoom }
        scroll(toConstrained: contentView.bounds)
        onZoom?()
    }

    /// The end of an image that scrolls gets clear of the buttons.
    private func updateInsets(for zoom: CGFloat) {
        let fits = imageView.frame.height * zoom < area.height + 0.01
        let bottom = fits ? Self.margin : GlassButton.clearance
        contentInsets = NSEdgeInsets(top: topInset + Self.margin, left: Self.margin, bottom: bottom, right: Self.margin)
        // The scrollers stay at the edges, below the title bar.
        scrollerInsets = NSEdgeInsets(top: -Self.margin, left: -Self.margin, bottom: -bottom, right: -Self.margin)
    }

    // MARK: - Zoomable

    var zoom: CGFloat { magnification }
    var zoomRange: ClosedRange<CGFloat> { minMagnification...maxMagnification }

    func setZoom(_ zoom: CGFloat, at point: NSPoint?) {
        let point = point ?? NSPoint(x: area.midX, y: area.midY)
        let center = contentView.convert(point, from: self)
        updateInsets(for: clamped(zoom))
        magnification = clamped(zoom)
        isInDefaultSize = !canZoomOut
        // The same place of the image goes back to the point, which new insets move too.
        let now = contentView.convert(point, from: self)
        scroll(toConstrained: contentView.bounds.offsetBy(dx: center.x - now.x, dy: center.y - now.y))
    }

    /// Not `allowsMagnification`: with it, the image jumps out of view when a pinch starts while it is exactly as wide as
    /// the window, a size where AppKit itself likes to end one (macOS 27.3).
    override func magnify(with event: NSEvent) { pinch(with: event) }
    override func smartMagnify(with event: NSEvent) { toggleZoom(with: event) }

    override func scrollWheel(with event: NSEvent) {
        if !hasImage || !zoomByScrolling(with: event) { super.scrollWheel(with: event) }
    }

    /// Called whenever the image is scrolled or zoomed.
    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        guard magnification != lastZoom else { return }
        lastZoom = magnification
        onZoom?()
        if let window, window.isKeyWindow { updateCursor(at: window.mouseLocationOutsideOfEventStream) }
    }

    // MARK: - Dragging

    /// Where the mouse was last while it drags the image, in the window.
    private var dragPoint: NSPoint?

    /// Whether a part of the image is out of view.
    private var canMove: Bool {
        guard hasImage else { return false }
        let size = imageView.frame.size
        return size.width * zoom > area.width + 0.5 || size.height * zoom > area.height + 0.5
    }

    /// Clicks on the image arrive here, those on a scroller there.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let view = super.hitTest(point)
        return view?.isDescendant(of: contentView) == true ? self : view
    }

    override func mouseDown(with event: NSEvent) {
        guard canMove, isBelowTitleBar(event.locationInWindow) else { return super.mouseDown(with: event) }
        dragPoint = event.locationInWindow
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let last = dragPoint else { return super.mouseDragged(with: event) }
        let point = event.locationInWindow
        dragPoint = point
        scroll(toConstrained: contentView.bounds.offsetBy(dx: (last.x - point.x) / magnification, dy: (last.y - point.y) / magnification))
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        guard dragPoint != nil else { return super.mouseUp(with: event) }
        dragPoint = nil
        updateCursor(at: event.locationInWindow)
    }

    override func mouseEntered(with event: NSEvent) { updateCursor(at: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { updateCursor(at: event.locationInWindow) }
    override func cursorUpdate(with event: NSEvent) { updateCursor(at: event.locationInWindow) }

    private func isBelowTitleBar(_ location: NSPoint) -> Bool {
        convert(location, from: nil).y >= topInset  // flipped
    }

    /// An open hand where the image can be dragged. Only the strip that drags the sidebar's edge has its own cursor.
    private func updateCursor(at location: NSPoint) {
        guard dragPoint == nil, bounds.contains(convert(location, from: nil)),
              let view = window?.contentView?.hitTest(location), !(view is SidebarDividerView) else { return }
        (view === self && canMove && isBelowTitleBar(location) ? NSCursor.openHand : .arrow).set()
    }
}

/// Centers its document in a direction where it fits between the insets.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView?.frame, let insets = enclosingScrollView?.contentInsets, frame.width > 0, rect.width > 0 else { return rect }
        // The insets keep their size on screen. The clip view's own ones are already scaled, for its last bounds.
        let scale = rect.width / frame.width
        let (left, right) = (insets.left * scale, insets.right * scale)
        let (top, bottom) = (insets.top * scale, insets.bottom * scale)
        // On whole points, where a small image is sharp.
        func aligned(_ value: CGFloat) -> CGFloat { (value / scale).rounded() * scale }
        if document.width <= (rect.width - left - right) * 1.0001 {
            rect.origin.x = aligned(document.midX - (rect.width + left - right) / 2)
        } else {
            rect.origin.x = min(max(proposedBounds.minX, document.minX - left), document.maxX + right - rect.width)
        }
        if document.height <= (rect.height - top - bottom) * 1.0001 {
            rect.origin.y = aligned(document.midY - (rect.height + bottom - top) / 2)  // not flipped
        } else {
            rect.origin.y = min(max(proposedBounds.minY, document.minY - bottom), document.maxY + top - rect.height)
        }
        return rect
    }
}
