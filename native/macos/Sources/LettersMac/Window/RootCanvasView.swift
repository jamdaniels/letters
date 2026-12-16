import Cocoa

/// Window content: paints the opaque canvas background, accepts dropped files, and handles Escape
/// that no focused control used.
final class RootCanvasView: NSView {
    var onFileDrop: (([URL]) -> Void)?
    var onEscape: (() -> Bool)?

    private var isDropHighlighted = false {
        didSet {
            if isDropHighlighted != oldValue {
                needsDisplay = true
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    // NSWindow swallows cancelOperation:, so Escape is handled here, below the window.
    override func cancelOperation(_ sender: Any?) {
        if onEscape?() == true {
            return
        }
        super.cancelOperation(sender)
    }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        layer?.backgroundColor = Palette.cgColor(Palette.bg, for: effectiveAppearance)
        if isDropHighlighted {
            layer?.borderWidth = 2
            layer?.borderColor = Palette.cgColor(Palette.accent.withAlphaComponent(0.7), for: effectiveAppearance)
        } else {
            layer?.borderWidth = 0
            layer?.borderColor = nil
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let valid = !FileDrop.fileURLs(from: sender).isEmpty
        isDropHighlighted = valid
        return valid ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropHighlighted = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        isDropHighlighted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropHighlighted = false
        let urls = FileDrop.fileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onFileDrop?(urls)
        return true
    }
}
