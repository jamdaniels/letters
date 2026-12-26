import Cocoa

/// Fades its content out at the bottom and top while there is more to scroll in that direction. With an inset at the
/// top, the content scrolls on below the title bar and fades there.
///
/// Always uses overlay scrollers. AppKit resets `scrollerStyle` to the system preference (legacy with a mouse
/// connected); a legacy scroller narrows the text, so text that barely fits could rewrap and toggle it endlessly.
final class EditorScrollView: NSScrollView {
    static let topFade: CGFloat = 20
    static let bottomFade: CGFloat = 48

    private let fade = CAGradientLayer()
    /// What `fade` was last set up for.
    private var fadeState: [CGFloat] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        automaticallyAdjustsContentInsets = false
        wantsLayer = true
        layer?.mask = fade
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    /// Height of the title bar, where it covers the content.
    var titleBarHeight: CGFloat = 0 {
        didSet { if titleBarHeight != oldValue { updateFade() } }
    }

    /// The part at the top where content is faded or covered.
    var topClearance: CGFloat {
        guard titleBarHeight > 0 else { return Self.topFade }
        // Text starts a little lower. A page starts right below the title bar.
        return contentInsets.top > 0 ? titleBarHeight + 8 : titleBarHeight
    }

    /// How far the content is scrolled, 0 at its start.
    var scrollOffset: CGFloat {
        get { contentView.bounds.minY + contentInsets.top }
        set {
            contentView.scroll(to: NSPoint(x: 0, y: newValue - contentInsets.top))
            reflectScrolledClipView(contentView)
        }
    }

    /// Scrolls back from beyond the end of the content, e.g. after it got shorter.
    func scrollIntoBounds() { scroll(toConstrained: contentView.bounds) }

    override func layout() {
        super.layout()
        verticalPageScroll = topClearance + Self.bottomFade  // paging leaves out what is faded
        updateFade()
    }

    /// Called whenever the content scrolls or changes its size.
    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        updateFade()
    }

    /// Stays the same while the title bar has its background: two changes at once would flash.
    /// The last points before an end bring the full strength back gradually.
    private func updateFade() {
        guard let layer, bounds.height > 0 else { return }
        let below = (documentView?.frame.maxY ?? 0) + contentInsets.bottom - contentView.bounds.maxY
        let bottom = 1 - min(1, max(0, below / Self.bottomFade))
        // Nothing but scrolled content is ever below the title bar, except for a page, which draws its background there.
        let top = titleBarHeight > 0 ? 0 : 1 - min(1, max(0, scrollOffset / Self.topFade))
        let isFlipped = layer.contentsAreFlipped()
        let state = [top, bottom, titleBarHeight, layer.bounds.width, layer.bounds.height, isFlipped ? 1 : 0]
        guard state != fadeState else { return }
        fadeState = state
        let middle = titleBarHeight > 0 ? 0.2 : (1 + top) / 2
        let end = (titleBarHeight > 0 ? titleBarHeight : Self.topFade) / bounds.height
        let colors = [top, middle, 1, 1, bottom].map { NSColor(white: 0, alpha: $0).cgColor }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = layer.bounds
        fade.startPoint = CGPoint(x: 0.5, y: isFlipped ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: isFlipped ? 1 : 0)
        fade.colors = colors
        fade.locations = [0, end * 0.6, end, max(end, 1 - Self.bottomFade / bounds.height), 1] as [NSNumber]
        CATransaction.commit()
    }
}
