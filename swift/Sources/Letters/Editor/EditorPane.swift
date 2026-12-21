import Cocoa
import LettersCore

// MARK: - Per-Tab Editor Pane (TextView + own undo stack + scroll position)

/// The window has a single editor scroll view; each tab's text view is swapped in as its document view.
/// One scroll view keeps the titlebar's scroll edge effect (and its hover state) stable across tab switches.
@MainActor
final class EditorPane: NSObject, NSTextViewDelegate {
    let tabID: UUID
    let textView = LettersTextView()
    /// How far the text was scrolled when this pane was last shown, measured from the bottom of the toolbar and
    /// Find bar, because the bar can open or close while another tab is shown.
    var savedScrollOffset: CGFloat = 0
    /// Each tab keeps its own undo history (otherwise all text views share the window's UndoManager).
    private let undoManager = UndoManager()

    var onTextChanged: ((UUID) -> Void)?
    var onFileURLsDropped: (([URL]) -> Void)?

    init(tab: TabRecord, font: NSFont, spellcheck: Bool) {
        self.tabID = tab.id
        super.init()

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

// MARK: - Editor Scroll View

/// Always uses overlay scrollers. AppKit resets `scrollerStyle` to the system preference (legacy with a mouse
/// connected); a legacy scroller narrows the text, so text that barely fits could rewrap and toggle it endlessly.
final class EditorScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }
}
