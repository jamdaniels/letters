import Cocoa
import LettersCore

/// The plain-text editor. Code files are colored while the text itself stays plain.
final class LettersTextView: DocumentTextView {
    private var appliedFont: NSFont?
    /// Small enough for the margin beside the text.
    private var numberFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    private var digitWidth: CGFloat = 0
    /// Whether the placeholder was visible after the last text change.
    private var showedPlaceholder = true
    private var highlightTask: Task<Void, Never>?

    /// Language of the code, or nil for text.
    var language: String? {
        didSet {
            guard language != oldValue else { return }
            updateHighlighting()
            updateLineNumbers()
            // Corrections, completions and spaces added around pasted words would change code.
            let isProse = language == nil
            isAutomaticSpellingCorrectionEnabled = isProse && NSSpellChecker.isAutomaticSpellingCorrectionEnabled
            isAutomaticTextCompletionEnabled = isProse && NSSpellChecker.isAutomaticTextCompletionEnabled
            smartInsertDeleteEnabled = isProse
            inlinePredictionType = isProse ? .default : .no
        }
    }

    private static func paragraphStyle(font: NSFont? = nil) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.4
        if let font, font.isFixedPitch {
            // The default tab stops don't match the characters and end after twelve.
            p.tabStops = []
            p.defaultTabInterval = 4 * (" " as NSString).size(withAttributes: [.font: font]).width
        }
        return p
    }

    override init() {
        super.init()
        isRichText = false
        allowsUndo = true
        defaultParagraphStyle = Self.paragraphStyle()

        // Plain-text ergonomics: keep native IME/accents, avoid unsolicited smart substitutions.
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isGrammarCheckingEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func textAttributes(font: NSFont) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: Palette.text, .paragraphStyle: Self.paragraphStyle(font: font)]
    }

    private func adopt(font: NSFont) -> [NSAttributedString.Key: Any] {
        appliedFont = font
        numberFont = font.withSize(min(10, font.pointSize))
        digitWidth = ("0" as NSString).size(withAttributes: [.font: numberFont]).width
        if let lm = documentLayoutManager {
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
        updateLineNumbers()
        needsDisplay = true
    }

    func apply(spellcheck: Bool) {
        if isContinuousSpellCheckingEnabled != spellcheck {
            isContinuousSpellCheckingEnabled = spellcheck
            if !spellcheck { setSpellingState(0, range: NSRange(location: 0, length: textStorage?.length ?? 0)) }
        }
    }

    func setPlainText(_ text: String, font: NSFont) {
        let attrs = adopt(font: font)
        textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attrs))
        typingAttributes = attrs
        showedPlaceholder = text.isEmpty
        undoManager?.removeAllActions()
        setSelectedRange(NSRange(location: 0, length: 0))
        updateHighlighting()
        updateLineNumbers()
        needsDisplay = true
    }

    /// Only touches what changed, so the rest keeps its layout and colors.
    func replaceText(_ text: String) {
        guard let font = appliedFont else { return }
        replaceContent(with: text) { storage, change in
            let inserted = (text as NSString).substring(with: change.new)
            storage.replaceCharacters(in: change.old, with: NSAttributedString(string: inserted, attributes: textAttributes(font: font)))
            updateLineNumbers()
        }
        showedPlaceholder = text.isEmpty
        updateHighlighting()
        needsDisplay = true
    }

    // MARK: - Code colors

    /// Small texts are colored right away, which takes about 10 ms at most; larger ones in the background, and edits of
    /// those after a short pause.
    private func updateHighlighting(afterEdit: Bool = false) {
        highlightTask?.cancel()
        guard let language, let length = textStorage?.length, length <= CodeHighlighter.maxLength else { return setHighlighting([]) }
        let code = string
        guard length > 20_000 else { return setHighlighting(CodeHighlighter.colors(for: code, language: language, until: .now + .milliseconds(200))) }
        highlightTask = Task { [weak self] in
            if afterEdit { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            let coloring = Task.detached(priority: .userInitiated) { CodeHighlighter.colors(for: code, language: language, until: .now + .seconds(5)) }
            let colors = await withTaskCancellationHandler { await coloring.value } onCancel: { coloring.cancel() }
            guard !Task.isCancelled else { return }
            self?.setHighlighting(colors)
        }
    }

    /// Temporary attributes only affect drawing, so coloring never lays out text or lands in Undo.
    private func setHighlighting(_ colors: [CodeHighlighter.ColoredRange]) {
        guard let layoutManager, let length = textStorage?.length else { return }
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: length))
        for item in colors where NSMaxRange(item.range) <= length {
            layoutManager.addTemporaryAttribute(.foregroundColor, value: item.role.color, forCharacterRange: item.range)
        }
    }

    // MARK: - Clicks

    /// Overriding this makes AppKit select text the way it did before macOS 27. The gesture recognizers it uses since then
    /// put the caret at the end of the last line with text for clicks on or below an empty last line (TextKit 1, macOS 27.3).
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
    }

    // MARK: - Line breaks and indentation

    /// Keeps the file's kind of line break and, in code, the indentation.
    override func insertNewline(_ sender: Any?) {
        let text = string as NSString
        let firstBreak = text.rangeOfCharacter(from: .newlines).location
        let isCRLF = firstBreak != NSNotFound && firstBreak + 1 < text.length && text.substring(with: NSRange(location: firstBreak, length: 2)) == "\r\n"
        let indentation = language == nil ? "" : lineBeforeSelection.prefix { $0 == " " || $0 == "\t" }
        guard isCRLF || !indentation.isEmpty else { return super.insertNewline(sender) }
        insertText((isCRLF ? "\r\n" : "\n") + indentation, replacementRange: selectedRange())
    }

    /// In code, Tab indents like the rest of the file, or all selected lines.
    override func insertTab(_ sender: Any?) {
        guard language != nil else { return super.insertTab(sender) }
        if (string as NSString).substring(with: selectedRange()).contains(where: \.isNewline) {
            replaceSelectedLines { $0.indented($1) }
        } else {
            insertText(indentation.insertion(after: lineBeforeSelection), replacementRange: selectedRange())
        }
    }

    override func insertBacktab(_ sender: Any?) {
        guard language != nil else { return super.insertBacktab(sender) }
        replaceSelectedLines { $0.outdented($1) }
    }

    private var indentation: CodeIndentation {
        CodeIndentation(of: string, fallback: ["go", "makefile", "mk"].contains(language) ? "\t" : "    ")
    }

    private var lineBeforeSelection: String {
        let text = string as NSString
        let location = selectedRange().location
        let start = text.lineRange(for: NSRange(location: location, length: 0)).location
        return text.substring(with: NSRange(location: start, length: location - start))
    }

    private func replaceSelectedLines(_ change: (CodeIndentation, String) -> String) {
        let selection = selectedRange()
        let range = (string as NSString).lineRange(for: selection)
        let lines = (string as NSString).substring(with: range)
        let changed = change(indentation, lines)
        guard changed != lines else { return }
        insertText(changed, replacementRange: range)
        let length = (changed as NSString).length
        // A caret stays at its place in the line.
        setSelectedRange(selection.length > 0
            ? NSRange(location: range.location, length: length)
            : NSRange(location: max(range.location, selection.location + length - range.length), length: 0))
    }

    // MARK: - Line numbers

    /// Code reserves their place even while they are hidden, so it doesn't move between View and Edit.
    var showsLineNumbers = false {
        didSet { if showsLineNumbers != oldValue { needsDisplay = true } }
    }
    /// Space between the line numbers and the text.
    private static let numberGap: CGFloat = 6
    /// Where each line of code starts; empty for text.
    private var lineStarts: [Int] = []

    private func updateLineNumbers() {
        let old = lineStarts.count
        lineStarts = language == nil ? [] : LineIndex.starts(in: string)
        // Up to three digits fit in the margin; more widen it a little.
        let width = CGFloat(String(lineStarts.count).count) * digitWidth + Self.numberGap + 2
        gutterWidth = language == nil ? 0 : max(0, (width - Self.minSideInset).rounded(.up))
        // The lines below an edit move.
        if lineStarts.count != old { needsDisplay = true }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard showsLineNumbers, let layoutManager, let textContainer, let font = appliedFont, let length = textStorage?.length else { return }
        let origin = textContainerOrigin
        guard rect.minX < origin.x else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: Palette.placeholder]
        // On the baseline of the code.
        let drop = layoutManager.defaultBaselineOffset(for: font) - layoutManager.defaultBaselineOffset(for: numberFont)
        func draw(_ number: Int, y: CGFloat) {
            let label = "\(number)" as NSString
            // Code fonts are fixed-pitch.
            label.draw(at: NSPoint(x: origin.x - Self.numberGap - CGFloat(label.length) * digitWidth, y: origin.y + y + drop), withAttributes: attributes)
        }
        let glyphs = layoutManager.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -bounds.width, dy: 0), in: textContainer)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        for line in LineIndex.line(at: characters.location, in: lineStarts)..<lineStarts.count {
            let start = lineStarts[line]
            guard start < length else {
                // The empty line after the last line break.
                if layoutManager.extraLineFragmentTextContainer != nil { draw(line + 1, y: layoutManager.extraLineFragmentUsedRect.minY) }
                break
            }
            guard start < NSMaxRange(characters) else { break }
            draw(line + 1, y: layoutManager.lineFragmentUsedRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: start), effectiveRange: nil).minY)
        }
    }

    // MARK: - Placeholder

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard textStorage?.length == 0, !hasMarkedText() else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: CGFloat(LettersDefaults.fontSize)),
            .foregroundColor: Palette.placeholder,
            .paragraphStyle: Self.paragraphStyle(),
        ]
        let origin = textContainerOrigin
        let width = bounds.width - origin.x * 2
        (LettersDefaults.placeholder as NSString).draw(
            in: NSRect(x: origin.x, y: origin.y, width: max(0, width), height: 200),
            withAttributes: attrs
        )
    }

    override func didChangeText() {
        super.didChangeText()
        if language != nil { updateHighlighting(afterEdit: true) }
        updateLineNumbers()
        // Only the empty <-> non-empty transition affects the placeholder.
        let showsPlaceholder = textStorage?.length == 0
        if showsPlaceholder != showedPlaceholder {
            showedPlaceholder = showsPlaceholder
            needsDisplay = true
        }
    }
}
