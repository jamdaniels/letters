import Cocoa
import LettersCore

/// Shows the image of a tab in the middle of the window's scroll view: in its own size, or smaller to fit.
final class ImageDocumentView: NSView {
    private static let margin: CGFloat = 24

    /// Height of the title bar, which covers the top of the view.
    var topInset: CGFloat = 0 {
        didSet { if topInset != oldValue { needsLayout = true } }
    }

    private let imageView = NSImageView()
    private let messageLabel = NSTextField(labelWithString: DocumentError.unreadableImage.localizedDescription)
    private var shown: (path: String?, version: FileVersion?)?

    init() {
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]

        imageView.imageScaling = .scaleProportionallyDown
        imageView.animates = true
        imageView.unregisterDraggedTypes()  // dropped files open, like anywhere in the window
        messageLabel.textColor = Palette.textMuted
        messageLabel.alignment = .center
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.maximumNumberOfLines = 0
        for view in [imageView, messageLabel] { addSubview(view) }
    }

    /// Without constraints: they would shrink this view to the height of a small image, at the top of the window.
    override func layout() {
        super.layout()
        var bounds = bounds
        bounds.size.height -= topInset  // the view isn't flipped
        let area = bounds.insetBy(dx: min(Self.margin, bounds.width / 2), dy: min(Self.margin, bounds.height / 2))
        imageView.frame = area
        let height = messageLabel.sizeThatFits(area.size).height
        messageLabel.frame = NSRect(x: area.minX, y: (area.midY - height / 2).rounded(), width: area.width, height: height)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Takes the focus from the text shown before, so that keys don't reach the sidebar or nothing at all.
    override var acceptsFirstResponder: Bool { true }

    /// Reads the image again only if the file is another one or changed.
    func show(_ tab: TabRecord) {
        if let shown, shown == (tab.filePath, tab.diskVersion) { return }
        shown = (tab.filePath, tab.diskVersion)
        let image = tab.fileURL.flatMap(NSImage.init(contentsOf:))
        imageView.image = image
        imageView.setAccessibilityLabel(tab.title)
        messageLabel.isHidden = image != nil
    }

    /// Frees the image while a text is shown.
    func clear() {
        shown = nil
        imageView.image = nil
    }
}
