import Cocoa
import LettersCore

// MARK: - Per-Tab Editor Pane (ScrollView + TextView + own undo stack)

@MainActor
final class EditorPane: NSObject, NSTextViewDelegate {
    let tabID: UUID
    let scrollView = NSScrollView()
    let textView = LettersTextView()
    /// Each tab keeps its own undo history (otherwise all text views share the window's UndoManager).
    private let undoManager = UndoManager()

    var onTextChanged: ((UUID) -> Void)?
    var onFileURLsDropped: (([URL]) -> Void)?

    init(tab: TabRecord, font: NSFont, spellcheck: Bool) {
        self.tabID = tab.id
        super.init()

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = true
        scrollView.documentView = textView

        textView.delegate = self
        textView.onFileURLsDropped = { [weak self] urls in
            self?.onFileURLsDropped?(urls)
        }
        textView.apply(font: font)
        textView.apply(spellcheck: spellcheck)
        textView.setPlainText(tab.content, font: font)
    }

    var text: String { textView.string }
    var caretLocation: Int { textView.selectedRange().location }

    func undoManager(for view: NSTextView) -> UndoManager? {
        undoManager
    }

    func textDidChange(_ notification: Notification) {
        onTextChanged?(tabID)
    }
}
