import AppKit
import LettersCore
import Testing
@testable import Letters

/// Editing code keeps the file's indentation and line breaks.
@MainActor
struct CodeEditingTests {
    private func editor(_ text: String, language: String? = "swift", select range: NSRange) -> LettersTextView {
        let view = LettersTextView()
        view.language = language
        view.setPlainText(text, font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        view.setSelectedRange(range)
        return view
    }

    @Test func returnKeepsIndentationAndLineBreaks() {
        let code = editor("a {\r\n  b", select: NSRange(location: 8, length: 0))
        code.insertNewline(nil)
        #expect(code.string == "a {\r\n  b\r\n  ")
        let prose = editor("  a", language: nil, select: NSRange(location: 3, length: 0))
        prose.insertNewline(nil)
        #expect(prose.string == "  a\n")
    }

    @Test func tabFollowsTheFile() {
        let spaces = editor("a\n  b\n    c\n\nd", select: NSRange(location: 1, length: 0))
        spaces.insertTab(nil)
        #expect(spaces.string == "a \n  b\n    c\n\nd")
        let tabs = editor("a\n\tb\n", select: NSRange(location: 0, length: 0))
        tabs.insertTab(nil)
        #expect(tabs.string == "\ta\n\tb\n")
    }

    @Test func tabShiftsSelectedLinesAndBack() {
        let text = "a\r\n  b\r\n\r\nc"
        let view = editor(text, select: NSRange(location: 0, length: (text as NSString).length))
        let window = NSWindow()
        window.contentView = view  // for its undo manager
        view.insertTab(nil)
        #expect(view.string == "  a\r\n    b\r\n\r\n  c")
        view.undoManager?.undo()
        #expect(view.string == text)
        view.undoManager?.redo()
        view.selectAll(nil)
        view.insertBacktab(nil)
        #expect(view.string == text)
    }

    @Test func codeIsNotCorrected() {
        let view = editor("a", select: NSRange(location: 0, length: 0))
        #expect(!view.isAutomaticSpellingCorrectionEnabled && !view.smartInsertDeleteEnabled)
    }

    @Test func linesAreNumbered() {
        #expect(LineIndex.starts(in: "") == [0])
        let starts = LineIndex.starts(in: "a\r\nb\rc\n")
        #expect(starts == [0, 3, 5, 7])
        #expect([0, 2, 3, 6, 7].map { LineIndex.line(at: $0, in: starts) } == [0, 0, 1, 2, 3])
    }

    /// Code stays in place between View and Edit, also when the numbers need more than the margin.
    @Test(arguments: [10, 1_000, 10_000]) func lineNumbersDontMoveTheCode(lines: Int) throws {
        let code = String(repeating: "let a = 1\n", count: lines)
        let tab = TabRecord(content: code, filePath: "/tmp/a.swift", diskSnapshot: code)
        let pane = EditorPane(tab: tab, style: EditorStyle(font: .systemFont(ofSize: 15), spellcheck: false), openFolder: nil, mode: .view)
        let view = try #require(pane.textView as? LettersTextView)
        pane.update(tab: tab, style: EditorStyle(font: .systemFont(ofSize: 15), spellcheck: false))
        view.setFrameSize(NSSize(width: 600, height: 400))
        func place() -> [CGFloat] { [view.textContainerOrigin.x, view.textContainerOrigin.y, view.textContainer!.size.width] }
        let viewed = place()
        #expect(!view.showsLineNumbers && (view.gutterWidth > 0) == (lines >= 1_000))
        pane.toggleReading()
        #expect(view.showsLineNumbers && place() == viewed)
    }

    /// View mode must not change the text, also not through Undo.
    @Test func viewModeIsReadOnly() throws {
        let tab = TabRecord(content: "let a = 1", filePath: "/tmp/a.swift", diskSnapshot: "let a = 1")
        let style = EditorStyle(font: .systemFont(ofSize: 15), spellcheck: false)
        let pane = EditorPane(tab: tab, style: style, openFolder: nil, mode: .edit)
        let view = try #require(pane.textView as? LettersTextView)
        let window = NSWindow()
        window.contentView = view
        view.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        #expect(pane.text == "xlet a = 1" && view.showsLineNumbers)
        pane.toggleReading()
        #expect(pane.textView === view && !view.isEditable && !view.showsLineNumbers)
        view.undoManager?.undo()
        #expect(pane.text == "xlet a = 1")
        pane.toggleReading()
        view.undoManager?.undo()
        #expect(pane.text == "let a = 1")
        #expect(!EditorPane(tab: TabRecord(content: "note"), style: style, openFolder: nil, mode: .view).isReading)
    }
}
