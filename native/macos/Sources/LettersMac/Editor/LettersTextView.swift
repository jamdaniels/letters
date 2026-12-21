import Cocoa

/// Paints Find matches behind the text and fits the caret to it: `lineHeightMultiple` adds its extra space above
/// the glyphs, and the caret spans a line's used rect, so used rects are trimmed to the text height.
private final class EditorLayoutManager: NSLayoutManager {
    var textLineHeight: CGFloat = 0
    var findResult: FindResult = .empty()

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard !findResult.matches.isEmpty, let length = textStorage?.length, let container = textContainers.first else { return }
        let visible = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        for index in findResult.matchIndices(overlapping: visible) {
            let match = findResult.matches[index]
            guard NSMaxRange(match) <= length else { break }
            (index == findResult.activeIndex ? Palette.findActive : Palette.findMatch).setFill()
            enumerateEnclosingRects(
                forGlyphRange: glyphRange(forCharacterRange: match, actualCharacterRange: nil),
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: container
            ) { rect, _ in
                rect.offsetBy(dx: origin.x, dy: origin.y).fill(using: .sourceOver)
            }
        }
    }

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
    var onFileDrop: (([URL]) -> Void)?

    private var appliedFont: NSFont?
    /// Whether the placeholder was visible after the last text change.
    private var showedPlaceholder = true
    /// Whether the drag over the editor carries files to open; read once per drag.
    private var isDraggingFiles = false

    static let paragraphStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.4
        return p
    }()

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        configureDefaults()
    }

    /// TextKit 1 stack with non-contiguous layout: fast for plain text and large files.
    convenience init() {
        let storage = NSTextStorage()
        let layoutManager = EditorLayoutManager()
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
        textContainerInset = NSSize(width: 26, height: 10)
        defaultParagraphStyle = LettersTextView.paragraphStyle

        // Plain-text ergonomics: keep native IME/accents, avoid unsolicited smart substitutions.
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isGrammarCheckingEnabled = false

        registerForDraggedTypes([.fileURL])
    }

    private func textAttributes(font: NSFont) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: Palette.text, .paragraphStyle: LettersTextView.paragraphStyle]
    }

    private func adopt(font: NSFont) -> [NSAttributedString.Key: Any] {
        appliedFont = font
        if let lm = layoutManager as? EditorLayoutManager {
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

    func apply(spellcheck: Bool) {
        if isContinuousSpellCheckingEnabled != spellcheck {
            isContinuousSpellCheckingEnabled = spellcheck
        }
    }

    func apply(font: NSFont, spellcheck: Bool) {
        apply(font: font)
        apply(spellcheck: spellcheck)
    }

    func setPlainText(_ text: String, font: NSFont, spellcheck: Bool) {
        let attrs = adopt(font: font)
        self.font = font
        textColor = Palette.text
        apply(spellcheck: spellcheck)
        textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attrs))
        typingAttributes = attrs
        showedPlaceholder = text.isEmpty
        clearFindHighlights()
        undoManager?.removeAllActions()
        setSelectedRange(NSRange(location: 0, length: 0))
        needsDisplay = true
    }

    // MARK: - Find Highlights

    /// The layout manager paints the matches, so only the visible ones cost anything.
    func updateFindHighlights(_ result: FindResult, selectAndScroll: Bool) {
        setFindResult(result)
        if selectAndScroll, let active = result.activeRange, let storage = textStorage, NSMaxRange(active) <= storage.length {
            setSelectedRange(active)
            scrollRangeToVisible(active)
        }
    }

    func clearFindHighlights() {
        setFindResult(.empty())
    }

    private func setFindResult(_ result: FindResult) {
        guard let lm = layoutManager as? EditorLayoutManager, lm.findResult != result else { return }
        lm.findResult = result
        needsDisplay = true
    }

    // MARK: - Placeholder

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard textStorage?.length == 0, !hasMarkedText() else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: CGFloat(EditorDefaults.fontSize)),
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
        // Only the empty <-> non-empty transition affects the placeholder.
        let showsPlaceholder = textStorage?.length == 0
        if showsPlaceholder != showedPlaceholder {
            showedPlaceholder = showsPlaceholder
            needsDisplay = true
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: - Drag & Drop File Opening

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDraggingFiles = !FileDrop.fileURLs(from: sender).isEmpty
        return isDraggingFiles ? .copy : super.draggingEntered(sender)
    }

    /// Keeps the operation from `draggingEntered`; NSTextView would judge the files as text to insert.
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDraggingFiles ? .copy : super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = FileDrop.fileURLs(from: sender)
        if !urls.isEmpty {
            onFileDrop?(urls)
            return true
        }
        return super.performDragOperation(sender)
    }
}

@MainActor
enum FileDrop {
    static func fileURLs(from info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        return urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }
}
