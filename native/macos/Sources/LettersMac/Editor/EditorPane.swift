import Cocoa

// MARK: - Per-Tab Editor Pane (TextView + own undo stack + scroll position)

/// The window has a single editor scroll view; each tab's text view is swapped in as its document view.
/// One scroll view keeps the titlebar's scroll edge effect (and its hover state) stable across tab switches.
@MainActor
final class EditorPane: NSObject, NSTextViewDelegate {
    let tabID: UInt64
    let textView = LettersTextView()
    /// How far the text was scrolled when this pane was last shown, measured from the bottom of the toolbar and
    /// Find bar, because the bar can open or close while another tab is shown.
    var savedScrollOffset: CGFloat = 0
    /// Each tab keeps its own undo history (otherwise all text views share the window's UndoManager).
    private let tabUndoManager = UndoManager()

    var onTextChanged: ((UInt64) -> Void)?
    var onFileDrop: (([URL]) -> Void)?

    init(tabID: UInt64, content: String, font: NSFont, spellcheck: Bool) {
        self.tabID = tabID
        super.init()

        textView.delegate = self
        textView.onFileDrop = { [weak self] urls in
            self?.onFileDrop?(urls)
        }
        textView.setPlainText(content, font: font, spellcheck: spellcheck)
    }

    var text: String { textView.string }
    var hasContent: Bool { (textView.textStorage?.length ?? 0) > 0 }
    var caretLocation: Int { textView.selectedRange().location }

    func apply(font: NSFont, spellcheck: Bool) {
        textView.apply(font: font, spellcheck: spellcheck)
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        tabUndoManager
    }

    func textDidChange(_ notification: Notification) {
        onTextChanged?(tabID)
    }
}
