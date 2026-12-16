import Cocoa

/// Per-tab editor state: dedicated `NSTextView`, independent `UndoManager`, and saved scroll offset.
@MainActor
final class EditorPane: NSObject, NSTextViewDelegate {
    let tabID: UInt64
    let textView = LettersTextView()
    var savedScrollOrigin: NSPoint?

    private let tabUndoManager = UndoManager()

    var onTextChanged: ((UInt64) -> Void)?

    init(tabID: UInt64, content: String, font: NSFont) {
        self.tabID = tabID
        super.init()

        textView.delegate = self
        textView.setPlainText(content, font: font)
    }

    var text: String { textView.string }

    func undoManager(for view: NSTextView) -> UndoManager? {
        tabUndoManager
    }

    func textDidChange(_ notification: Notification) {
        onTextChanged?(tabID)
    }
}
