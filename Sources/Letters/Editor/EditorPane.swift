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
/// Markdown files have two text views, for reading and editing, each created when first shown.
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
    private var folder: URL?
    private var style: EditorStyle
    /// The text until the editor exists, which then owns it.
    private var source: String
    private(set) var isReading: Bool

    private var editorIfLoaded: LettersTextView?
    private var readerIfLoaded: MarkdownTextView?

    init(tab: TabRecord, style: EditorStyle) {
        self.tabID = tab.id
        self.style = style
        self.source = tab.content
        self.kind = DocumentKind(fileName: tab.fileURL?.lastPathComponent)
        self.folder = tab.fileURL?.deletingLastPathComponent()
        self.isReading = kind == .markdown && !tab.content.isEmpty
    }

    var canRead: Bool { kind == .markdown }
    var text: String { editorIfLoaded?.string ?? source }
    /// The text view on screen.
    var textView: DocumentTextView { isReading ? reader : editor }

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

    // MARK: - Style

    private var editorFont: NSFont {
        if case .code = kind { MarkdownRenderer.codeFont(for: style.font, scale: 0.95) } else { style.font }
    }

    private func applyStyle(to editor: LettersTextView) {
        editor.apply(font: editorFont)
        if case .code(let language) = kind {
            editor.language = language
            editor.apply(spellcheck: false)
            editor.maxColumnWidth = nil  // wrapped code is hard to read
        } else {
            editor.language = nil
            editor.apply(spellcheck: style.spellcheck)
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
        folder = tab.fileURL?.deletingLastPathComponent()
        if !canRead { isReading = false }
        if isReading { applyStyle(to: reader) } else { applyStyle(to: editor) }
    }

    /// The text changed outside the editor, e.g. on disk.
    func replaceText(_ text: String) {
        source = text
        editorIfLoaded?.setPlainText(text, font: editorFont)
        if isReading { applyStyle(to: reader) }
    }

    // MARK: - Reading and editing

    /// First line of the source on screen, to continue there after switching.
    var firstVisibleLine: Int {
        guard !isReading else { return reader.firstVisibleLine }
        let editor = editor
        let head = (editor.string as NSString).substring(to: editor.firstVisibleCharacter)
        return head.utf8.count { $0 == 0x0A } + 1
    }

    func scroll(toLine line: Int) {
        guard !isReading else { return reader.scroll(toLine: line) }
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
        textView.clearFindHighlights()
        isReading.toggle()
        if isReading { applyStyle(to: reader) } else { applyStyle(to: editor) }
    }

    // MARK: - NSTextViewDelegate

    func undoManager(for view: NSTextView) -> UndoManager? {
        undoManager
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
