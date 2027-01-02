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
        view.apply(font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        view.replaceText(text)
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

    /// Each command is one step in Undo, apart from typing.
    @Test func markdownCommandsAreUndoneOneByOne() throws {
        let style = EditorStyle(font: .systemFont(ofSize: 15), spellcheck: false)
        let pane = EditorPane(tab: TabRecord(content: ""), style: style, openFolder: nil, mode: .edit)
        let view = try #require(pane.textView as? LettersTextView)
        let window = NSWindow()
        window.contentView = view
        let undo = try #require(view.undoManager)
        undo.groupsByEvent = false
        let steps: [(() -> Void, String)] = [
            ({ view.insertText("- one", replacementRange: view.selectedRange()) }, "- one"),
            ({ view.toggleBold(nil) }, "- **one**"),
            ({ view.setSelectedRange(NSRange(location: 9, length: 0)); view.insertNewline(nil) }, "- **one**\n- "),
            ({ view.insertTab(nil) }, "- **one**\n  - "),
            ({ view.insertText("two", replacementRange: view.selectedRange()) }, "- **one**\n  - two"),
            ({ view.toggleLink(nil) }, "- **one**\n  - [two]()"),
        ]
        for (step, text) in steps {
            undo.beginUndoGrouping()
            step()
            undo.endUndoGrouping()
            #expect(view.string == text)
        }
        for text in steps.dropLast().reversed().map(\.1) + [""] {
            undo.undo()
            #expect(view.string == text)
        }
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
