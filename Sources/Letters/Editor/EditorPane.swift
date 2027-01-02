import Cocoa
import LettersCore

/// Typography all editors share.
struct EditorStyle: Equatable {
    var font: NSFont
    /// Longest line in characters; nil fills the window.
    var contentWidth: Int?
    var spellcheck: Bool
}

/// The window has a single editor scroll view; each tab's text view is swapped in as its document view.
/// Files are viewed or edited: Markdown has a text view for each, created when first shown, HTML and SVG are viewed as a
/// page, which scrolls by itself, and other text is viewed in its editor, made read-only. Notes are always edited.
@MainActor
final class EditorPane: NSObject, NSTextViewDelegate {
    /// Each tab keeps its own undo history (otherwise all text views share the window's UndoManager).
    private let undoManager = UndoManager()

    var onTextChanged: (() -> Void)?
    var onFileURLsDropped: (([URL]) -> Void)?
    var onOpenLinkedFile: ((URL) -> Void)?
    /// The text on screen was replaced while rendering in the background.
    var onRendered: (() -> Void)?

    private var file: URL?
    private var kind: DocumentKind { DocumentKind(fileName: file?.lastPathComponent) }
    private var style: EditorStyle
    /// The text until the editor exists, which then owns it.
    private var source: String
    private(set) var isReading: Bool
    private let isReadOnly: Bool

    private var editorIfLoaded: LettersTextView?
    private var readerIfLoaded: MarkdownTextView?
    private var pageIfLoaded: HTMLPageView?

    /// The folder in the sidebar, if any.
    private let openFolder: URL?

    init(tab: TabRecord, style: EditorStyle, openFolder: URL?, mode: OpenMode) {
        self.openFolder = openFolder
        self.style = style
        self.source = tab.content
        self.file = tab.fileURL
        self.isReadOnly = tab.isReadOnly
        self.isReading = tab.isReadOnly || (mode == .view && tab.fileURL != nil && !tab.content.isEmpty)
    }

    var canToggleReading: Bool { file != nil && !isReadOnly }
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
        editor.replaceText(source)
        return editor
    }

    private var reader: MarkdownTextView {
        if let readerIfLoaded { return readerIfLoaded }
        let reader = MarkdownTextView()
        readerIfLoaded = reader
        reader.onFileURLsDropped = { [weak self] urls in self?.onFileURLsDropped?(urls) }
        reader.onOpenFile = { [weak self] url in self?.onOpenLinkedFile?(url) }
        if !isReadOnly { reader.onToggleTask = { [weak self] line in self?.toggleTask(onLine: line) } }
        applyStyle(to: reader)
        reader.onRendered = { [weak self] in self?.onRendered?() }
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
        // The theme may have changed while it wasn't shown.
        editor.needsDisplay = true
        editor.isEditable = !isReading
        let language = kind.codeLanguage
        editor.showsLineNumbers = !isReading && language != nil
        editor.language = language
        // Notes have no file type, but often have lists, and can be saved as Markdown.
        editor.editsMarkdown = isMarkdown || file == nil
        editor.apply(spellcheck: language == nil && style.spellcheck && !isReading)
        editor.maxColumnWidth = language == nil ? columnWidth : nil  // wrapped code is hard to read
    }

    private func applyStyle(to reader: MarkdownTextView) {
        reader.maxColumnWidth = columnWidth
        reader.show(text, folder: file?.deletingLastPathComponent(), font: style.font)
    }

    private var columnWidth: CGFloat? {
        style.contentWidth.map { (CGFloat($0) * style.font.averageCharacterWidth).rounded(.up) }
    }

    /// Brings the text view on screen up to date with the tab's file and the settings.
    func update(tab: TabRecord, style: EditorStyle) {
        self.style = style
        file = tab.fileURL
        refresh()
    }

    private func refresh(reloadPage: Bool = false) {
        switch surface {
        case .editor: applyStyle(to: editor)
        case .reader: applyStyle(to: reader)
        case .page: if let file { loadedPage.show(text, of: file, reload: reloadPage) }
        }
    }

    /// The text changed outside the editor, e.g. on disk. The caret and the scroll position stay at their place in it.
    func replaceText(_ text: String) {
        source = text
        undoManager.removeAllActions()
        editorIfLoaded?.replaceText(text)
        if isReading { refresh() }
    }

    /// Counts as an edit. The text keeps its length, so Undo in Edit mode still fits.
    private func toggleTask(onLine line: Int) {
        guard let changed = MarkdownEditing.togglingTask(onLine: line, in: text) else { return }
        source = changed
        editorIfLoaded?.replaceText(changed)
        refresh()
        onTextChanged?()
    }

    // MARK: - Reading and editing

    /// First line of the source on screen, to continue there after switching.
    var firstVisibleLine: Int {
        guard surface != .reader else { return reader.firstVisibleLine }
        let editor = editor
        return LineIndex.line(at: editor.firstVisibleCharacter, in: LineIndex.starts(in: editor.string)) + 1
    }

    func scroll(toLine line: Int) {
        guard surface != .reader else { return reader.scroll(toLine: line) }
        let starts = LineIndex.starts(in: editor.string)
        let location = starts[min(max(0, line - 1), starts.count - 1)]
        editor.setSelectedRange(NSRange(location: location, length: 0))
        editor.scrollToTop(character: location)
    }

    func toggleReading() {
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
        onTextChanged?()
    }
}
