import AppKit
import Testing
@testable import Letters

/// The text scrolls behind the fades and buttons, but its end and the caret stay clear of them.
@MainActor
struct TextEndTests {
    private func editor(_ text: String) -> (LettersTextView, EditorScrollView, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: .borderless, backing: .buffered, defer: true)
        let scrollView = EditorScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        window.contentView = scrollView
        let view = LettersTextView()
        view.setPlainText(text, font: .systemFont(ofSize: 14))
        view.setFrameSize(scrollView.contentSize)
        scrollView.documentView = view
        view.layOutFullText()
        return (view, scrollView, window)
    }

    @Test(arguments: ["one\ntwo\n", String(repeating: "line\n", count: 100)])
    func clicksBelowTheTextReachTheLastLine(text: String) {
        let (view, _, window) = editor(text)
        view.scrollToEndOfDocument(nil)
        #expect(view.characterIndexForInsertion(at: NSPoint(x: 100, y: view.bounds.maxY - 2)) == (text as NSString).length)
        withExtendedLifetime(window) {}
    }

    @Test func caretStaysClearOfTheButtons() {
        let (view, scrollView, window) = editor(String(repeating: "line\n", count: 100))
        func gaps(at location: Int) -> (above: CGFloat, below: CGFloat) {
            view.setSelectedRange(NSRange(location: location, length: 0))
            view.scrollRangeToVisible(view.selectedRange())
            let line = view.layoutManager!.lineFragmentUsedRect(forGlyphAt: min(location, 499), effectiveRange: nil).offsetBy(dx: 0, dy: view.textContainerOrigin.y)
            return (line.minY - scrollView.contentView.bounds.minY, scrollView.contentView.bounds.maxY - line.maxY)
        }
        #expect(gaps(at: 300).below >= GlassButton.clearance)
        #expect(gaps(at: 499).below >= GlassButton.clearance)
        #expect(gaps(at: 100).above >= EditorScrollView.topFade)
        withExtendedLifetime(window) {}
    }

    @Test func textStaysClearOfTheTitleBar() {
        let (view, scrollView, window) = editor(String(repeating: "line\n", count: 100))
        scrollView.titleBarHeight = 52
        scrollView.contentInsets.top = 52
        view.scrollToBeginningOfDocument(nil)
        #expect(scrollView.scrollOffset == 0)
        view.scrollToEndOfDocument(nil)
        view.setSelectedRange(NSRange(location: 100, length: 0))
        view.scrollRangeToVisible(view.selectedRange())
        let line = view.layoutManager!.lineFragmentUsedRect(forGlyphAt: 100, effectiveRange: nil).offsetBy(dx: 0, dy: view.textContainerOrigin.y)
        #expect(line.minY - scrollView.contentView.bounds.minY >= 52)
        withExtendedLifetime(window) {}
    }
}
