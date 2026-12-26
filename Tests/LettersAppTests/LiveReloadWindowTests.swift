import Cocoa
import LettersCore
import Testing
import WebKit
@testable import Letters

/// What a whole window shows and asks when other apps change its files.
@MainActor
@Suite(.serialized)
final class LiveReloadWindowTests {
    private let folder: URL
    private let controller: MainWindowController

    init() throws {
        _ = NSApplication.shared
        folder = FileManager.default.temporaryDirectory.appending(path: "letters-window-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let session = folder.appending(path: "session.json")
        controller = MainWindowController(session: SessionStore.load(from: session), sessionURL: session, isMain: false)
        // Sheets need a visible window.
        controller.window?.alphaValue = 0
        controller.window?.orderBack(nil)
        controller.didFinishLaunching()
    }

    isolated deinit {
        controller.window?.orderOut(nil)
        try? FileManager.default.removeItem(at: folder)
    }

    private func views<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
        guard let view else { return [] }
        return (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    private var window: NSWindow? { controller.window }
    private var scrollView: EditorScrollView? {
        views(EditorScrollView.self, in: window?.contentView).first { $0.documentView is DocumentTextView || $0.documentView is WKWebView }
    }
    private var editor: LettersTextView? { scrollView?.documentView as? LettersTextView }

    private func write(_ text: String, to name: String) throws {
        try Data(text.utf8).write(to: folder.appending(path: name))
    }

    private func open(_ name: String, _ text: String) async throws {
        try write(text, to: name)
        controller.openFiles(urls: [folder.appending(path: name)])
        #expect(await eventually { self.window?.title == name })
        try await Task.sleep(for: .milliseconds(700))
    }

    private func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<250 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func answer(_ title: String) async throws {
        #expect(await eventually { self.window?.attachedSheet != nil })
        let buttons = views(NSButton.self, in: window?.attachedSheet?.contentView)
        try #require(buttons.first { $0.title == title }).performClick(nil)
        #expect(await eventually { self.window?.attachedSheet == nil })
    }

    @Test(arguments: [true, false])
    func asksWhichVersionToKeep(keepsEdits: Bool) async throws {
        try await open("a.txt", "one")
        let file = folder.appending(path: "a.txt")
        controller.toggleReading(nil)
        let editor = try #require(editor)
        editor.insertText("mine ", replacementRange: NSRange(location: 0, length: 0))
        try write("theirs", to: "a.txt")
        #expect(await eventually { self.window?.attachedSheet != nil })
        // It changes again before the answer.
        try write("theirs, later", to: "a.txt")
        try await answer(keepsEdits ? "Keep Edits" : "Reload")
        #expect(await eventually { editor.string == (keepsEdits ? "mine one" : "theirs, later") })
        #expect(await eventually { self.window?.isDocumentEdited == keepsEdits })
        // Asked once per change, and saving doesn't ask again.
        try await Task.sleep(for: .seconds(1))
        #expect(window?.attachedSheet == nil)
        #expect(try String(contentsOf: file, encoding: .utf8) == "theirs, later")
        guard keepsEdits else { return }
        controller.saveDocument(nil)
        #expect(await eventually { (try? String(contentsOf: file, encoding: .utf8)) == "mine one" })
        #expect(window?.attachedSheet == nil)
    }

    @Test func asksAboutABackgroundTabOnceItIsShown() async throws {
        try await open("a.txt", "one")
        controller.toggleReading(nil)
        try #require(editor).insertText("mine ", replacementRange: NSRange(location: 0, length: 0))
        try await open("b.txt", "other")
        try write("theirs", to: "a.txt")
        try await Task.sleep(for: .milliseconds(1200))
        #expect(window?.attachedSheet == nil)
        controller.showPreviousTab(nil)
        try await answer("Reload")
        #expect(await eventually { self.editor?.string == "theirs" })
    }

    @Test func staysAtItsPlace() async throws {
        let name = "a.md"
        let lines = (1...400).map { "Line \($0).\n" }
        try await open(name, lines.joined(separator: "\n"))
        let scrollView = try #require(scrollView)
        let view = try #require(scrollView.documentView as? DocumentTextView)
        scrollView.scrollOffset = 3000
        func top() -> String {
            let text = view.string as NSString
            return text.substring(with: text.lineRange(for: NSRange(location: view.firstVisibleCharacter, length: 0)))
        }
        let (before, offset) = (top(), scrollView.scrollOffset)
        try write((["New.\n", "New.\n"] + lines + ["End.\n"]).joined(separator: "\n"), to: name)
        #expect(await eventually { view.string.contains("End.") })
        #expect(top() == before && scrollView.scrollOffset > offset)
        try write("Short.", to: name)
        #expect(await eventually { view.string.hasPrefix("Short.") })
        #expect(await eventually { scrollView.scrollOffset == 0 })
    }

    @Test func pagesAndSVGsShowTheNewVersion() async throws {
        func result(_ script: String) async -> String? {
            guard let page = scrollView?.documentView as? WKWebView else { return nil }
            return try? await page.evaluateJavaScript(script) as? String
        }
        try await open("a.html", "<p>one</p>")
        #expect(await eventually { await result("document.body.innerText") == "one" })
        try write("<p>two</p>", to: "a.html")
        #expect(await eventually { await result("document.body.innerText") == "two" })

        func svg(_ width: Int) -> String { "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(width)\" height=\"20\"/>" }
        let width = "'' + document.images[0]?.naturalWidth"
        try await open("a.svg", svg(30))
        #expect(await eventually { await result(width) == "30" })
        try write(svg(50), to: "a.svg")
        #expect(await eventually { await result(width) == "50" })
    }

    /// Pages leave no gap beside the sidebar; text stays clear of the strip that drags the divider.
    @Test func pagesReachTheSidebarsEdge() async throws {
        try await open("a.html", "<body style=\"margin: 0; background: red\">one")
        let dividers = views(SidebarDividerView.self, in: window?.contentView)
        let divider = try #require(dividers.first)
        func gap() throws -> CGFloat {
            window?.contentView?.layoutSubtreeIfNeeded()
            let view = try #require(scrollView)
            return view.convert(view.bounds, to: nil).minX - divider.convert(divider.bounds, to: nil).minX
        }
        #expect(try gap() == 0)
        controller.toggleFileSidebar(nil)
        #expect(await eventually { !divider.isHidden && (try? gap()) == SidebarDividerView.lineX + 1 })
        #expect(scrollView?.documentView is WKWebView)
        #expect(scrollView?.documentView?.frame.width == scrollView?.contentSize.width)
        // The strip still takes the mouse over the page.
        let point = divider.convert(NSPoint(x: SidebarDividerView.width - 1, y: 100), to: nil)
        #expect(window?.contentView?.hitTest(point) === divider)

        controller.toggleReading(nil)
        #expect(editor != nil)
        // The sidebar may still be sliding in, and the text's gap grows with it.
        #expect(await eventually { (try? gap()) == SidebarDividerView.width })
        controller.toggleReading(nil)
        #expect(try gap() == SidebarDividerView.lineX + 1)
    }
}
