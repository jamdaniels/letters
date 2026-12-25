import Cocoa

/// Shows an image that can be zoomed in, from its default size on.
@MainActor
protocol Zoomable: NSView {
    var zoom: CGFloat { get }
    /// Starts at the default size.
    var zoomRange: ClosedRange<CGFloat> { get }
    /// Zooms around a point of the view, by default the middle of what is visible.
    func setZoom(_ zoom: CGFloat, at point: NSPoint?)
    /// Called when the zoom or its range changed.
    var onZoom: (() -> Void)? { get set }
}

extension Zoomable {
    private static var step: CGFloat { 1.25 }

    var canZoomIn: Bool { zoom < zoomRange.upperBound * 0.999 }
    var canZoomOut: Bool { zoom > zoomRange.lowerBound * 1.001 }

    func zoomIn() { setZoom(zoom * Self.step, at: nil) }
    func zoomOut() { setZoom(zoom / Self.step, at: nil) }
    func resetZoom() { setZoom(zoomRange.lowerBound, at: nil) }

    func pinch(with event: NSEvent) {
        setZoom(zoom * (1 + event.magnification), at: convert(event.locationInWindow, from: nil))
    }

    /// Zooms around the mouse if ⌘ is held. Returns false for regular scrolling.
    func zoomByScrolling(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else { return false }
        // Not while a flick on a trackpad runs out.
        guard event.momentumPhase.isEmpty, event.scrollingDeltaY != 0 else { return true }
        // A trackpad reports points; a wheel lines, and many of them for a step when it turns fast.
        let steps = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 20 : min(max(event.scrollingDeltaY, -3), 3)
        setZoom(zoom * pow(1.1, steps), at: convert(event.locationInWindow, from: nil))
        return true
    }

    /// Between the default size and twice that, by a double tap with two fingers.
    func toggleZoom(with event: NSEvent) {
        setZoom(canZoomOut ? zoomRange.lowerBound : zoom * 2, at: convert(event.locationInWindow, from: nil))
    }

    func clamped(_ zoom: CGFloat) -> CGFloat {
        min(max(zoom, zoomRange.lowerBound), zoomRange.upperBound)
    }
}

/// A slider between − and + on glass that zooms an image.
final class ZoomControl: NSGlassEffectView {
    /// The image on screen. The control hides without one.
    weak var target: (any Zoomable)? {
        didSet {
            if oldValue !== target { oldValue?.onZoom = nil }
            target?.onZoom = { [weak self] in self?.update() }
            isHidden = target == nil
            update()
        }
    }

    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private lazy var outButton = makeButton("minus", tooltip: "Zoom Out (⌘−)", action: #selector(zoomOut))
    private lazy var inButton = makeButton("plus", tooltip: "Zoom In (⌘+)", action: #selector(zoomIn))

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        cornerRadius = GlassButton.height / 2
        slider.controlSize = .small
        slider.target = self
        slider.action = #selector(slide)
        slider.setAccessibilityLabel("Zoom")
        let stack = NSStackView(views: [outButton, slider, inButton])
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        contentView = stack
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: GlassButton.height),
            slider.widthAnchor.constraint(equalToConstant: 100),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func makeButton(_ symbolName: String, tooltip: String, action: Selector) -> NSButton {
        let button = NSButton(frame: .zero)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = .symbol(symbolName, pointSize: 12, weight: .medium, label: tooltip)
        button.contentTintColor = Palette.text
        button.toolTip = tooltip
        button.target = self
        button.action = action
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 26),
            button.heightAnchor.constraint(equalToConstant: GlassButton.height),
        ])
        return button
    }

    /// The same distance on the slider always zooms by the same factor.
    private func update() {
        guard let target else { return }
        let range = target.zoomRange
        slider.doubleValue = log(target.zoom / range.lowerBound) / log(range.upperBound / range.lowerBound)
        slider.setAccessibilityValueDescription("\(Int((target.zoom * 100).rounded())) %")
        outButton.isEnabled = target.canZoomOut
        inButton.isEnabled = target.canZoomIn
    }

    @objc private func slide() {
        guard let target else { return }
        let range = target.zoomRange
        target.setZoom(range.lowerBound * pow(range.upperBound / range.lowerBound, slider.doubleValue), at: nil)
    }

    @objc private func zoomIn() { target?.zoomIn() }
    @objc private func zoomOut() { target?.zoomOut() }

    // MARK: - Mouse

    override var mouseDownCanMoveWindow: Bool { false }

    /// Otherwise the one of the image or page below would stay.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    // Gestures over the control reach the image, like anywhere else on it.
    override func scrollWheel(with event: NSEvent) { target?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { target?.magnify(with: event) }
    override func smartMagnify(with event: NSEvent) { target?.smartMagnify(with: event) }
}
