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
    var onFileDrop: (([URL]) -> Void)?

    private var appliedFont: NSFont?
    private var findResult = FindResult(query: "", matches: [], activeIndex: nil)
    /// False once the text, appearance or highlights changed since the last full highlight pass.
    private var findHighlightsAreCurrent = false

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
        findResult = FindResult(query: "", matches: [], activeIndex: nil)
        findHighlightsAreCurrent = false
        undoManager?.removeAllActions()
        setSelectedRange(NSRange(location: 0, length: 0))
        needsDisplay = true
    }

    // MARK: - Find Highlights

    /// Navigating within an unchanged result restyles only the previous and new active match;
    /// any other change (query, text, appearance) rebuilds all highlights.
    func updateFindHighlights(_ result: FindResult, selectAndScroll: Bool) {
        let previous = findResult
        findResult = result
        guard let lm = layoutManager, let storage = textStorage else { return }
        let length = storage.length

        if findHighlightsAreCurrent, previous.query == result.query, previous.matches == result.matches {
            if previous.activeIndex != result.activeIndex {
                for (index, color) in [(previous.activeIndex, Palette.findMatch), (result.activeIndex, Palette.findActive)] {
                    guard let index, index < result.matches.count, NSMaxRange(result.matches[index]) <= length else { continue }
                    lm.addTemporaryAttribute(.backgroundColor, value: Palette.resolvedColor(color, for: effectiveAppearance), forCharacterRange: result.matches[index])
                }
            }
        } else {
            if length > 0 {
                lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: length))
            }
            let matchColor = Palette.resolvedColor(Palette.findMatch, for: effectiveAppearance)
            let activeColor = Palette.resolvedColor(Palette.findActive, for: effectiveAppearance)
            for (index, range) in result.matches.enumerated() where NSMaxRange(range) <= length {
                lm.addTemporaryAttribute(.backgroundColor, value: index == result.activeIndex ? activeColor : matchColor, forCharacterRange: range)
            }
            findHighlightsAreCurrent = true
        }

        if selectAndScroll, let active = result.activeRange, NSMaxRange(active) <= length {
            setSelectedRange(active)
            scrollRangeToVisible(active)
        }
    }

    func clearFindHighlights() {
        findResult = FindResult(query: "", matches: [], activeIndex: nil)
        findHighlightsAreCurrent = false
        guard let lm = layoutManager, let storage = textStorage, storage.length > 0 else { return }
        lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: storage.length))
    }

    private func rebuildFindHighlights() {
        findHighlightsAreCurrent = false
        guard !findResult.matches.isEmpty else { return }
        updateFindHighlights(findResult, selectAndScroll: false)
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
        // Before super: its text-change notification reruns Find, which then rebuilds valid highlights.
        findHighlightsAreCurrent = false
        super.didChangeText()
        // Only the empty <-> non-empty transition affects the placeholder.
        if (textStorage?.length ?? 0) <= 1 { needsDisplay = true }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        rebuildFindHighlights()
        needsDisplay = true
    }

    // MARK: - Drag & Drop File Opening

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !FileDrop.fileURLs(from: sender).isEmpty { return .copy }
        return super.draggingEntered(sender)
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
