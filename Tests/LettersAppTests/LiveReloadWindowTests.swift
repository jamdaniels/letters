import Cocoa
import LettersCore
import Testing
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
    private var editor: LettersTextView? { views(LettersTextView.self, in: window?.contentView).first }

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

    @Test func failedAutosavesAreReportedOnce() async throws {
        try await open("a.txt", "one")
        controller.toggleReading(nil)
        controller.adopt(Settings(autosave: true))
        let editor = try #require(editor)
        func type(_ text: String) { editor.insertText(text, replacementRange: NSRange(location: 0, length: 0)) }
        let file = folder.appending(path: "a.txt")
        // Locked, like in Finder.
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path) }
        type("mine ")
        try await answer("OK")
        type("still ")
        try await Task.sleep(for: .seconds(2))
        #expect(window?.attachedSheet == nil)
        #expect(editor.string == "still mine one" && window?.isDocumentEdited == true)

        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: file.path)
        type("now ")
        #expect(await eventually { self.window?.isDocumentEdited == false })
        #expect(try String(contentsOf: file, encoding: .utf8) == "now still mine one")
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
}
