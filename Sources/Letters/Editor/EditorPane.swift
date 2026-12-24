import Cocoa
import LettersCore

/// Typography all editors share.
struct EditorStyle: Equatable {
    var font: NSFont
    /// Longest line in characters; nil fills the window.
    var contentWidth: Int?
    var spellcheck: Bool
}

// MARK: - Per-Tab Editor Pane (text views + own undo stack + scroll position)

/// The window has a single editor scroll view; each tab's text view is swapped in as its document view.
/// One scroll view keeps the titlebar's scroll edge effect (and its hover state) stable across tab switches.
/// Files are viewed or edited: Markdown has a text view for each, created when first shown, HTML and SVG are viewed as a
/// page, which scrolls by itself, and other text is viewed in its editor, made read-only. Notes are always edited.
@MainActor
final class EditorPane: NSObject, NSTextViewDelegate {
    let tabID: UUID
    /// How far the text was scrolled when this pane was last shown, measured from the bottom of the toolbar and
    /// Find bar, because the bar can open or close while another tab is shown.
    var savedScrollOffset: CGFloat = 0
    /// Each tab keeps its own undo history (otherwise all text views share the window's UndoManager).
    private let undoManager = UndoManager()

    var onTextChanged: ((UUID) -> Void)?
    var onFileURLsDropped: (([URL]) -> Void)?
    var onOpenLinkedFile: ((URL) -> Void)?
    /// The text on screen was replaced while rendering in the background.
    var onRendered: ((UUID) -> Void)?

    private var kind: DocumentKind
    private var file: URL?
    private var folder: URL? { file?.deletingLastPathComponent() }
    private var style: EditorStyle
    /// The text until the editor exists, which then owns it.
    private var source: String
    private(set) var isReading: Bool

    private var editorIfLoaded: LettersTextView?
    private var readerIfLoaded: MarkdownTextView?
    private var pageIfLoaded: HTMLPageView?

    /// The folder in the sidebar, if any.
    private let openFolder: URL?

    init(tab: TabRecord, style: EditorStyle, openFolder: URL?, mode: OpenMode) {
        self.openFolder = openFolder
        self.tabID = tab.id
        self.style = style
        self.source = tab.content
        self.kind = DocumentKind(fileName: tab.fileURL?.lastPathComponent)
        self.file = tab.fileURL
        self.isReading = mode == .view && tab.fileURL != nil && !tab.content.isEmpty
    }

    var canRead: Bool { file != nil }
    var isMarkdown: Bool { kind == .markdown }
    var text: String { editorIfLoaded?.string ?? source }

    private enum Surface { case editor, reader, page }

    /// Which of the views is on screen.
    private var surface: Surface {
        guard isReading else { return .editor }
        return switch kind {
        case .markdown: .reader
        case .html, .svg: .page
        case .text, .code: .editor
        }
    }

    /// The text view on screen; nil while a page is shown.
    var textView: DocumentTextView? {
        switch surface {
        case .editor: editor
        case .reader: reader
        case .page: nil
        }
    }

    /// The page on screen, if any.
    var page: HTMLPageView? { surface == .page ? loadedPage : nil }

    private var editor: LettersTextView {
        if let editorIfLoaded { return editorIfLoaded }
        let editor = LettersTextView()
        editorIfLoaded = editor
        editor.delegate = self
        editor.onFileURLsDropped = { [weak self] urls in self?.onFileURLsDropped?(urls) }
        applyStyle(to: editor)
        editor.setPlainText(source, font: editorFont)
        return editor
    }

    private var reader: MarkdownTextView {
        if let readerIfLoaded { return readerIfLoaded }
        let reader = MarkdownTextView()
        readerIfLoaded = reader
        reader.onFileURLsDropped = { [weak self] urls in self?.onFileURLsDropped?(urls) }
        reader.onOpenFile = { [weak self] url in self?.onOpenLinkedFile?(url) }
        applyStyle(to: reader)
        reader.onRendered = { [weak self] in
            guard let self else { return }
            onRendered?(tabID)
        }
        return reader
    }

    private var loadedPage: HTMLPageView {
        if let pageIfLoaded { return pageIfLoaded }
        let page = HTMLPageView(openFolder: openFolder)
        pageIfLoaded = page
        page.onOpenFile = { [weak self] url in self?.onOpenLinkedFile?(url) }
        return page
    }

    // MARK: - Style

    private var editorFont: NSFont {
        kind.codeLanguage == nil ? style.font : MarkdownRenderer.codeFont(for: style.font, scale: 0.95)
    }

    private func applyStyle(to editor: LettersTextView) {
        editor.apply(font: editorFont)
        editor.isEditable = !isReading
        editor.showsLineNumbers = !isReading && kind.codeLanguage != nil
        if let language = kind.codeLanguage {
            editor.language = language
            editor.apply(spellcheck: false)
            editor.maxColumnWidth = nil  // wrapped code is hard to read
        } else {
            editor.language = nil
            editor.apply(spellcheck: style.spellcheck && !isReading)
            editor.maxColumnWidth = columnWidth
        }
    }

    private func applyStyle(to reader: MarkdownTextView) {
        reader.maxColumnWidth = columnWidth
        reader.show(text, folder: folder, font: style.font)
    }

    private var columnWidth: CGFloat? {
        style.contentWidth.map { (CGFloat($0) * style.font.averageCharacterWidth).rounded(.up) }
    }

    /// Brings the text view on screen up to date with the tab's file and the settings.
    func update(tab: TabRecord, style: EditorStyle) {
        self.style = style
        kind = DocumentKind(fileName: tab.fileURL?.lastPathComponent)
        file = tab.fileURL
        if !canRead { isReading = false }
        refresh()
    }

    private func refresh(reloadPage: Bool = false) {
        switch surface {
        case .editor: applyStyle(to: editor)
        case .reader: applyStyle(to: reader)
        case .page: if let file { loadedPage.show(text, of: file, reload: reloadPage) }
        }
    }

    /// The text changed outside the editor, e.g. on disk.
    func replaceText(_ text: String) {
        source = text
        undoManager.removeAllActions()
        editorIfLoaded?.setPlainText(text, font: editorFont)
        if isReading { refresh() }
    }

    // MARK: - Reading and editing

    /// First line of the source on screen, to continue there after switching.
    var firstVisibleLine: Int {
        guard surface != .reader else { return reader.firstVisibleLine }
        let editor = editor
        let head = (editor.string as NSString).substring(to: editor.firstVisibleCharacter)
        return head.utf8.count { $0 == 0x0A } + 1
    }

    func scroll(toLine line: Int) {
        guard surface != .reader else { return reader.scroll(toLine: line) }
        let text = editor.string as NSString
        var location = 0
        for _ in 1..<max(1, line) {
            let next = NSMaxRange(text.lineRange(for: NSRange(location: location, length: 0)))
            guard next < text.length else { break }
            location = next
        }
        editor.setSelectedRange(NSRange(location: location, length: 0))
        editor.scrollToTop(character: location)
    }

    func toggleReading() {
        guard canRead else { return }
        textView?.clearFindHighlights()
        isReading.toggle()
        refresh(reloadPage: true)
    }

    // MARK: - NSTextViewDelegate

    /// None in View mode, so that Undo can't change the text.
    func undoManager(for view: NSTextView) -> UndoManager? {
        isReading ? nil : undoManager
    }

    func textDidChange(_ notification: Notification) {
        onTextChanged?(tabID)
    }
}

// MARK: - Editor Scroll View

/// Always uses overlay scrollers. AppKit resets `scrollerStyle` to the system preference (legacy with a mouse
/// connected); a legacy scroller narrows the text, so text that barely fits could rewrap and toggle it endlessly.
class EditorScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }
}
