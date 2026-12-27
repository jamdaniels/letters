import Cocoa
import LettersCore

extension NSAttributedString.Key {
    /// Marks inline code, which gets a rounded background.
    static let inlineCode = NSAttributedString.Key("letters.inlineCode")
}

/// Paints Find matches and inline code behind the text and fits the caret to it: `lineHeightMultiple` adds its extra space above
/// the glyphs, and the caret spans a line's used rect, so used rects are trimmed to the text height.
final class DocumentLayoutManager: NSLayoutManager {
    /// Extra space before and after inline code.
    static let inlineCodeSpace: CGFloat = 3.5

    var textLineHeight: CGFloat = 0
    var findResult: FindResult = .empty

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        drawInlineCode(forGlyphRange: glyphsToShow, at: origin)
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

    private func drawInlineCode(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard let textStorage, let container = textContainers.first else { return }
        let visible = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        textStorage.enumerateAttribute(.inlineCode, in: visible) { value, range, _ in
            guard value != nil, let font = textStorage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
            Palette.codeFill.setFill()
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, lineGlyphs, _ in
                let part = NSIntersectionRange(glyphs, lineGlyphs)
                guard part.length > 0 else { return }
                let bounds = self.boundingRect(forGlyphRange: part, in: container)
                let baseline = line.minY + self.location(forGlyphAt: part.location).y
                // The last glyph includes the space after the code.
                let maxX = NSMaxRange(part) == NSMaxRange(glyphs) ? bounds.maxX - Self.inlineCodeSpace : bounds.maxX
                let rect = NSRect(x: bounds.minX - 3, y: baseline - font.ascender - 1, width: maxX - bounds.minX + 6, height: font.ascender - font.descender + 2)
                NSBezierPath(roundedRect: rect.offsetBy(dx: origin.x, dy: origin.y), xRadius: 4, yRadius: 4).fill()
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

/// What the editor and the Markdown reader share: a text column of limited width, centered in the view, Find
/// highlights, and dropping files to open them.
class DocumentTextView: NSTextView {
    static let minSideInset: CGFloat = 26
    /// Space above the text. Part of the view, so it scrolls away with the text.
    private static let topInset: CGFloat = 32
    /// Lets the end of the text scroll clear of the buttons. Part of the view, so clicks there reach the last line.
    private static let bottomInset: CGFloat = GlassButton.clearance + 8
    /// Up to this size (UTF-16 units) the whole text is laid out when shown, which takes about 0.1 s at most.
    private static let fullLayoutLimit = 300_000

    var onFileURLsDropped: (([URL]) -> Void)?
    /// Whether the drag over the view carries files to open; read once per drag.
    private var isDraggingFiles = false
    private var layoutTask: Task<Void, Never>?

    /// Widest text column in points; nil fills the view.
    var maxColumnWidth: CGFloat? {
        didSet { if maxColumnWidth != oldValue { layoutColumn(forWidth: frame.width) } }
    }

    /// More room left of the text, for line numbers that don't fit in the margin.
    var gutterWidth: CGFloat = 0 {
        didSet { if gutterWidth != oldValue { layoutColumn(forWidth: frame.width) } }
    }

    var documentLayoutManager: DocumentLayoutManager? { layoutManager as? DocumentLayoutManager }

    /// TextKit 1 stack with non-contiguous layout: fast for plain text and large files.
    init() {
        let storage = NSTextStorage()
        let layoutManager = DocumentLayoutManager()
        layoutManager.allowsNonContiguousLayout = true
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)

        importsGraphics = false
        usesFindBar = false
        usesFindPanel = false
        drawsBackground = false
        isHorizontallyResizable = false
        isVerticallyResizable = true
        autoresizingMask = [.width]
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textContainerInset = NSSize(width: Self.minSideInset, height: (Self.topInset + Self.bottomInset) / 2)  // the origin puts the rest below
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - Text column

    /// The container is sized here rather than tracking the view, so text at its maximum width isn't laid out again
    /// while the window or sidebar changes size.
    private func layoutColumn(forWidth width: CGFloat) {
        guard let textContainer else { return }
        let column = min(maxColumnWidth ?? .greatestFiniteMagnitude, max(0, width - gutterWidth - Self.minSideInset * 2)).rounded(.down)
        if textContainer.size.width != column {
            textContainer.size.width = column
            scheduleFullLayout()
        }
        invalidateTextContainerOrigin()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize.width != frame.width { layoutColumn(forWidth: newSize.width) }
        super.setFrameSize(newSize)
    }

    override var textContainerOrigin: NSPoint {
        guard let textContainer else { return super.textContainerOrigin }
        return NSPoint(x: gutterWidth + max(0, (bounds.width - gutterWidth - textContainer.size.width) / 2).rounded(.down), y: Self.topInset)
    }

    // MARK: - Full layout

    /// Lays out the whole text on screen, so it can be scrolled to the end right away. AppKit would only lay out the
    /// visible part and guess the height of the rest until it gets there; larger texts are left to that.
    func layOutFullText() {
        guard enclosingScrollView != nil else { return }
        layOutText()
    }

    private func layOutText() {
        guard let layoutManager, let textContainer, let length = textStorage?.length, length <= Self.fullLayoutLimit else { return }
        layoutManager.ensureLayout(for: textContainer)
    }

    /// Waits until the width settles, to keep resizing the window or sidebar smooth.
    private func scheduleFullLayout() {
        layoutTask?.cancel()
        guard enclosingScrollView != nil else { return }
        layoutTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.layOutAfterResizing()
        }
    }

    func layOutAfterResizing() {
        layOutFullText()
    }

    /// Lays out the whole text from its start. The first line on screen stays where it is.
    func layOutFromStart() {
        guard let layoutManager, let textContainer, let textStorage, let scrollView = editorScrollView,
              textStorage.length > 0, textStorage.length <= Self.fullLayoutLimit
        else { return layOutFullText() }
        let offset = scrollView.scrollOffset
        let point = NSPoint(x: 0, y: max(0, offset - textContainerOrigin.y) + 1)
        let character = layoutManager.characterIndex(for: point, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        func top() -> CGFloat {
            layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: min(character, textStorage.length - 1)), effectiveRange: nil).minY
        }
        let old = top()
        layoutManager.invalidateLayout(forCharacterRange: textStorage.fullRange, actualCharacterRange: nil)
        layOutText()
        guard offset > 0, top() != old else { return }
        scrollView.scrollOffset = max(0, offset + top() - old)
        scrollView.scrollIntoBounds()
    }

    // MARK: - Scroll position

    private var editorScrollView: EditorScrollView? { enclosingScrollView as? EditorScrollView }

    /// The scroll view's `scrollOffset` when this view was last on screen.
    var savedScrollOffset: CGFloat = 0

    /// Replaces the text. The selection and the first line on screen stay at their place in it, on screen or not.
    func replaceContent(with text: String, _ replace: (NSTextStorage, TextChange) -> Void) {
        guard let textStorage, let layoutManager, let textContainer else { return }
        func lineTop(_ character: Int) -> CGFloat {
            layOutText()
            guard textStorage.length > 0 else { return 0 }
            return layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: min(character, textStorage.length - 1)), effectiveRange: nil).minY
        }
        let change = TextChange(from: string, to: text)
        let selection = selectedRange()
        let offset = editorScrollView?.scrollOffset ?? savedScrollOffset
        var first: (character: Int, top: CGFloat)?
        // At the start, new text above comes into view.
        if offset > 0, textStorage.length > 0 {
            layOutText()
            let point = NSPoint(x: 0, y: max(0, offset - textContainerOrigin.y) + 1)
            let character = layoutManager.characterIndex(for: point, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
            first = (character, lineTop(character))
        }

        replace(textStorage, change)
        setSelectedRange(change.map(selection))
        guard let first else { return }
        let target = max(0, offset + lineTop(change.map(first.character)) - first.top)
        if let scrollView = editorScrollView {
            scrollView.scrollOffset = target
            scrollView.scrollIntoBounds()
        } else {
            savedScrollOffset = target
        }
    }

    /// What is visible and not below the title bar.
    var uncoveredRect: NSRect {
        var rect = visibleRect
        guard let scrollView = editorScrollView else { return rect }
        let covered = max(0, scrollView.contentView.bounds.minY + scrollView.titleBarHeight - rect.minY)
        rect.origin.y += covered
        rect.size.height = max(0, rect.height - covered)
        return rect
    }

    /// The first character below the fade.
    var firstVisibleCharacter: Int {
        guard let layoutManager, let textContainer, let scrollView = editorScrollView, let length = textStorage?.length, length > 0 else { return 0 }
        let top = scrollView.contentView.bounds.minY + scrollView.topClearance - textContainerOrigin.y
        guard scrollView.scrollOffset > 0, top > 0 else { return 0 }
        return layoutManager.characterIndex(for: NSPoint(x: 0, y: top + 1), in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
    }

    /// Scrolls the line of a character to the top, just below the fade.
    func scrollToTop(character: Int) {
        guard let layoutManager, let scrollView = editorScrollView, let length = textStorage?.length, length > 0 else { return }
        let glyph = layoutManager.glyphIndexForCharacter(at: min(character, length - 1))
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + textContainerOrigin.y
        let target = NSPoint(x: 0, y: character == 0 ? -scrollView.contentInsets.top : line - scrollView.topClearance)
        scrollView.scroll(toConstrained: NSRect(origin: target, size: scrollView.contentView.bounds.size))
    }

    /// Keeps the caret and Find matches out of the fades and clear of the buttons. The first line brings the space above it.
    override func scrollToVisible(_ rect: NSRect) -> Bool {
        var (top, bottom) = (editorScrollView?.topClearance ?? 0, GlassButton.clearance)
        if let scrollView = editorScrollView, let layoutManager, layoutManager.numberOfGlyphs > 0,
           rect.minY < textContainerOrigin.y + layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).maxY {
            top = max(top, rect.minY + scrollView.contentInsets.top)
        }
        guard rect.height + top + bottom <= visibleRect.height else { return super.scrollToVisible(rect) }
        return super.scrollToVisible(NSRect(x: rect.minX, y: rect.minY - top, width: rect.width, height: rect.height + top + bottom))
    }

    // MARK: - Keyboard

    /// While the text is read-only, Space scrolls.
    override func keyDown(with event: NSEvent) {
        if !isEditable, event.charactersIgnoringModifiers == " " {
            if event.modifierFlags.contains(.shift) { scrollPageUp(nil) } else { scrollPageDown(nil) }
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: - Find Highlights

    /// The layout manager paints the matches, so only the visible ones cost anything.
    func applyFindHighlights(_ result: FindResult, selectAndScroll: Bool) {
        setFindResult(result)
        if selectAndScroll, let active = result.activeRange, let storage = textStorage, NSMaxRange(active) <= storage.length {
            setSelectedRange(active)
            scrollRangeToVisible(active)
        }
    }

    func clearFindHighlights() {
        setFindResult(.empty)
    }

    private func setFindResult(_ result: FindResult) {
        guard let lm = documentLayoutManager, lm.findResult != result else { return }
        lm.findResult = result
        needsDisplay = true
    }

    // MARK: - Cursor

    // NSTextView sets its cursor anywhere in its frame, also below the scroll bar and buttons that lie over it.

    override func mouseEntered(with event: NSEvent) {
        if !showsArrowCursor(event) { super.mouseEntered(with: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        if !showsArrowCursor(event) { super.mouseMoved(with: event) }
    }

    override func cursorUpdate(with event: NSEvent) {
        if !showsArrowCursor(event) { super.cursorUpdate(with: event) }
    }

    private func showsArrowCursor(_ event: NSEvent) -> Bool {
        let location = event.locationInWindow
        let hit = window?.contentView?.hitTest(location)
        // Quick Open has its own cursors.
        if sequence(first: hit, next: { $0?.superview }).contains(where: { $0 is QuickOpenView }) { return true }
        // The title bar, or a button that floats over the text.
        let isCovered = !uncoveredRect.contains(convert(location, from: nil)) || hit is GlassButton
        guard isCovered || isOverButton(location) || isOverScroller(location) else { return false }
        NSCursor.arrow.set()
        return true
    }

    /// Whether a button of the view is at a point in the window.
    func isOverButton(_ location: NSPoint) -> Bool { false }

    private func isOverScroller(_ location: NSPoint) -> Bool {
        guard let scrollView = enclosingScrollView, let scroller = scrollView.verticalScroller else { return false }
        let point = scroller.convert(location, from: nil)
        // While faded out, the scroller lets the mouse through. Its middle tells, as its edges always do.
        let middle = scroller.convert(NSPoint(x: scroller.bounds.midX, y: point.y), to: scrollView.superview)
        return scroller.bounds.contains(point) && scrollView.hitTest(middle) === scroller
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
            onFileURLsDropped?(urls)
            return true
        }
        return super.performDragOperation(sender)
    }
}

@MainActor
enum FileDrop {
    /// Dragged files and folders, or links to them.
    static func fileURLs(from info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        return urls.filter {
            let values = try? $0.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            return values?.isRegularFile == true || values?.isDirectory == true
        }
    }
}
