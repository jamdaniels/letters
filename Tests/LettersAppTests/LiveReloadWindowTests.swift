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

    /// Saving in TextEdit reports a file more than once, also while the question is already open.
    @Test(arguments: [true, false])
    func asksOnceWhenAChangeIsReportedTwice(keepsEdits: Bool) async throws {
        try await open("a.txt", "one")
        let file = folder.appending(path: "a.txt")
        controller.toggleReading(nil)
        let editor = try #require(editor)
        editor.insertText("mine ", replacementRange: NSRange(location: 0, length: 0))
        try write("theirs", to: "a.txt")
        #expect(await eventually { self.window?.attachedSheet != nil })
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try await Task.sleep(for: .seconds(1))
        // The window checks for a question when a sheet closes, while the answer is still being applied. Checking more
        // often makes it very likely that one check is faster.
        let controller = controller
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.didEndSheetNotification, object: window, queue: nil) { _ in
            MainActor.assumeIsolated {
                for _ in 0..<50 { controller.windowDidDeminiaturize(Notification(name: NSWindow.didDeminiaturizeNotification)) }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        try await answer(keepsEdits ? "Keep Edits" : "Reload")
        try await Task.sleep(for: .seconds(1))
        try #require(window?.attachedSheet == nil)
        #expect(editor.string == (keepsEdits ? "mine one" : "theirs"))
        // A later change is still noticed.
        editor.insertText("more ", replacementRange: NSRange(location: 0, length: 0))
        try write("theirs, later", to: "a.txt")
        try await answer("Reload")
        #expect(await eventually { editor.string == "theirs, later" })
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

    /// Closing a tab whose file changed asks about that once.
    @Test func cancelledSavesDoNotAskAgain() async throws {
        try await open("a.txt", "one")
        controller.toggleReading(nil)
        try #require(editor).insertText("mine ", replacementRange: NSRange(location: 0, length: 0))
        try await open("b.txt", "other")
        try write("theirs", to: "a.txt")
        try await Task.sleep(for: .milliseconds(1200))
        try controller.flushSession()
        let session = SessionStore.load(from: folder.appending(path: "session.json")).session
        controller.tabBarDidRequestCloseTab(id: try #require(session.tabs.first { $0.dirty }).id)
        try await answer("Save")
        try await answer("Cancel")
        try await Task.sleep(for: .seconds(1))
        #expect(window?.attachedSheet == nil)
        #expect(editor?.string == "mine one")
    }

    @Test func draftsAreSavedWhileTyping() async throws {
        try controller.flushSession()  // nothing from opening the window is left to save
        let editor = try #require(editor)
        editor.insertText("draft", replacementRange: NSRange(location: 0, length: 0))
        let session = folder.appending(path: "session.json")
        #expect(await eventually { SessionStore.load(from: session).session.tabs.first?.content == "draft" })
    }

    /// Without a copy, saving would destroy what is left of a damaged session.
    @Test func damagedSessionsWithoutACopyAreNotReplaced() throws {
        let damaged = folder.appending(path: "damaged", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: damaged, withIntermediateDirectories: true)
        let session = damaged.appending(path: "session.json")
        try Data("damaged".utf8).write(to: session)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: damaged.path)
        let loaded = SessionStore.load(from: session)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: damaged.path)
        let controller = MainWindowController(session: loaded, sessionURL: session, isMain: false)
        #expect(throws: SessionSavingDisabledError.self) { try controller.flushSession() }
        #expect(try String(contentsOf: session, encoding: .utf8) == "damaged")
    }

    /// A page isn't searched again when its tab is shown again, so what is known about it has to stay.
    @Test func pagesKeepThatNothingWasFound() async throws {
        try await open("a.html", "<p>one</p>")
        let page = try #require(scrollView?.documentView as? HTMLPageView)
        #expect(await eventually { (try? await page.evaluateJavaScript("document.body?.innerText") as? String) == "one" })
        controller.toggleFindBar(nil)
        let bars = views(FindBarView.self, in: window?.contentView)
        let bar = try #require(bars.first)
        let next = NSMenuItem(title: "", action: #selector(MainWindowController.findNextMatch(_:)), keyEquivalent: "")
        func search(_ query: String) {
            bar.query = query
            controller.findBarDidChangeQuery(query)
        }
        func shows(_ text: String) -> Bool { views(NSTextField.self, in: bar).contains { $0.stringValue == text } }
        search("two")
        #expect(await eventually { shows("0 matches") })
        controller.newTab(nil)
        controller.showPreviousTab(nil)
        #expect(shows("0 matches") && !controller.validateMenuItem(next))
        // The next version of the page may have it.
        try write("<p>two</p>", to: "a.html")
        #expect(await eventually { !shows("0 matches") && self.controller.validateMenuItem(next) })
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
