import Cocoa

/// Window content: paints the canvas, accepts dropped files and handles Escape that no focused control used.
final class RootCanvasView: NSView {
    var onFileURLsDropped: (([URL]) -> Void)?
    var onCancel: (() -> Void)?

    /// Where the canvas starts: left of it, the window is see-through for the sidebar's glass.
    var canvasMinX: CGFloat = 0 {
        didSet { if canvasMinX != oldValue { needsDisplay = true } }
    }

    private var isDropHighlighted = false {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { canvasMinX == 0 }

    // NSWindow swallows cancelOperation:, so Escape is handled here, below the window.
    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.bg.setFill()
        NSRect(x: canvasMinX, y: 0, width: bounds.width - canvasMinX, height: bounds.height).intersection(dirtyRect).fill()
        if isDropHighlighted {
            Palette.accent.withAlphaComponent(0.7).setStroke()
            let path = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
            path.lineWidth = 2
            path.stroke()
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let valid = !FileDrop.fileURLs(from: sender).isEmpty
        isDropHighlighted = valid
        return valid ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropHighlighted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropHighlighted = false
        let urls = FileDrop.fileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onFileURLsDropped?(urls)
        return true
    }
}
