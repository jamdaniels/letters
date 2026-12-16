import Cocoa

/// `lineHeightMultiple` adds its extra space above the glyphs, and the caret spans a
/// line's used rect. Trims used rects to the text height so the caret matches the text.
private final class CaretFittingLayoutManager: NSLayoutManager {
    var textLineHeight: CGFloat = 0

    override func setLineFragmentRect(_ fragmentRect: NSRect, forGlyphRange glyphRange: NSRange, usedRect: NSRect) {
        super.setLineFragmentRect(fragmentRect, forGlyphRange: glyphRange, usedRect: trimmed(usedRect))
    }

    override func setExtraLineFragmentRect(_ fragmentRect: NSRect, usedRect: NSRect, textContainer container: NSTextContainer) {
        super.setExtraLineFragmentRect(fragmentRect, usedRect: trimmed(usedRect), textContainer: container)
    }

    private func trimmed(_ rect: NSRect) -> NSRect {
        let extra = rect.height - textLineHeight
        guard textLineHeight > 0, extra > 0 else { return rect }
        var rect = rect
        rect.origin.y += extra
        rect.size.height = textLineHeight
        return rect
    }
}

final class LettersTextView: NSTextView {
    private var appliedFont: NSFont?

    static let paragraphStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.4
        return p
    }()

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        configureDefaults()
    }

    /// TextKit 1 stack with non-contiguous layout: fast for plain text and large notes.
    convenience init() {
        let storage = NSTextStorage()
        let layoutManager = CaretFittingLayoutManager()
        layoutManager.allowsNonContiguousLayout = true
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func configureDefaults() {
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        usesFindBar = false
        usesFindPanel = false
        drawsBackground = false
        isHorizontallyResizable = false
        isVerticallyResizable = true
        autoresizingMask = [.width]
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textContainerInset = NSSize(width: 26, height: 14)
        defaultParagraphStyle = LettersTextView.paragraphStyle

        // Plain-text defaults: keep native IME/accents, disable unsolicited substitutions.
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isGrammarCheckingEnabled = false
        isContinuousSpellCheckingEnabled = false
    }

    private func textAttributes(font: NSFont) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: Palette.text, .paragraphStyle: LettersTextView.paragraphStyle]
    }

    private func adopt(font: NSFont) -> [NSAttributedString.Key: Any] {
        appliedFont = font
        if let lm = layoutManager as? CaretFittingLayoutManager {
            lm.textLineHeight = ceil(lm.defaultLineHeight(for: font))
        }
        return textAttributes(font: font)
    }

    /// Restyles the whole text; a no-op when `font` is already applied.
    func apply(font: NSFont) {
        guard font != appliedFont else { return }
        let attrs = adopt(font: font)
        self.font = font
        textColor = Palette.text
        typingAttributes = attrs
        if let storage = textStorage, storage.length > 0 {
            storage.beginEditing()
            storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }
        needsDisplay = true
    }

    func setPlainText(_ text: String, font: NSFont) {
        let attrs = adopt(font: font)
        self.font = font
        textColor = Palette.text
        textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attrs))
        typingAttributes = attrs
        undoManager?.removeAllActions()
        setSelectedRange(NSRange(location: 0, length: 0))
        needsDisplay = true
    }

    // MARK: - Placeholder

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard textStorage?.length == 0, !hasMarkedText() else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: CGFloat(EditorDefaults.defaultFontSize)),
            .foregroundColor: Palette.placeholder,
            .paragraphStyle: LettersTextView.paragraphStyle,
        ]
        let origin = textContainerOrigin
        let width = bounds.width - origin.x * 2
        (EditorDefaults.placeholder as NSString).draw(
            in: NSRect(x: origin.x, y: origin.y, width: max(0, width), height: 200),
            withAttributes: attrs
        )
    }

    override func didChangeText() {
        super.didChangeText()
        if (textStorage?.length ?? 0) <= 1 {
            needsDisplay = true
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
