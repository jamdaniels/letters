import Cocoa

/// Fades its content out at the top and bottom while there is more to scroll in that direction.
///
/// Always uses overlay scrollers. AppKit resets `scrollerStyle` to the system preference (legacy with a mouse
/// connected); a legacy scroller narrows the text, so text that barely fits could rewrap and toggle it endlessly.
final class EditorScrollView: NSScrollView {
    static let topFade: CGFloat = 20
    static let bottomFade: CGFloat = 48

    private let fade = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.mask = fade
        // Paging leaves out what is faded.
        verticalPageScroll = Self.topFade + Self.bottomFade
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    override func layout() {
        super.layout()
        updateFade()
    }

    /// Called whenever the content scrolls or changes its size.
    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        updateFade()
    }

    /// The last points before an end bring the full strength back gradually.
    private func updateFade() {
        guard let layer, bounds.height > 0 else { return }
        let above = contentView.bounds.minY
        let below = (documentView?.frame.maxY ?? 0) + contentInsets.bottom - contentView.bounds.maxY
        let top = NSColor(white: 0, alpha: 1 - min(1, max(0, above / Self.topFade))).cgColor
        let bottom = NSColor(white: 0, alpha: 1 - min(1, max(0, below / Self.bottomFade))).cgColor
        let opaque = NSColor.black.cgColor
        let isFlipped = layer.contentsAreFlipped()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = layer.bounds
        fade.startPoint = CGPoint(x: 0.5, y: isFlipped ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: isFlipped ? 1 : 0)
        fade.colors = [top, opaque, opaque, bottom]
        fade.locations = [0, min(0.5, Self.topFade / bounds.height) as NSNumber, max(0.5, 1 - Self.bottomFade / bounds.height) as NSNumber, 1]
        CATransaction.commit()
    }
}
