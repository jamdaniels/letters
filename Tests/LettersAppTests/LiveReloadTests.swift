import Cocoa
import LettersCore
import Testing
@testable import Letters

/// Open files that other apps change, with real files and file events.
@MainActor
final class LiveReloadTests: DocumentControllerDelegate {
    let window: NSWindow? = nil
    private let folder: URL
    private let tabs = TabManager()
    private let documents: DocumentController
    private var replacements = 0

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "letters-reload-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "sub"), withIntermediateDirectories: true)
        documents = DocumentController(tabs: tabs, closedTabs: ClosedTabHistory())
        documents.delegate = self
        documents.startWatching()
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    func documentsDidChange(replaced: Set<UUID>, removed: Set<UUID>) {
        replacements += replaced.count
        documents.tabsDidChange()
    }

    func documentWasOpened(_ url: URL) {}
    func documentWasAutosaved(_ id: UUID) {}

    private func write(_ text: String, to name: String, atomically: Bool = false) throws {
        try Data(text.utf8).write(to: folder.appending(path: name), options: atomically ? .atomic : [])
    }

    /// Opens a new file and waits until it is followed.
    private func open(_ name: String, _ text: String) async throws -> UUID {
        try write(text, to: name)
        await documents.open([folder.appending(path: name)])
        try await Task.sleep(for: .milliseconds(700))
        return tabs.activeTabID
    }

    private func tab(_ id: UUID) throws -> TabRecord { try #require(tabs.tab(id: id)) }

    @Test func cleanTabsFollowTheirFiles() async throws {
        let background = try await open("a.txt", "one")
        let active = try await open("sub/b.txt", "one")
        try write("two", to: "a.txt")
        try write("two", to: "sub/b.txt", atomically: true)
        #expect(await eventually { tabs.tabs.allSatisfy { $0.content == "two" } })
        // The file that replaced the first one is followed too, also through many quick writes.
        for index in 0...50 { try write("number \(index)", to: "sub/b.txt", atomically: index.isMultiple(of: 2)) }
        #expect(await eventually { tabs.tab(id: active)?.content == "number 50" })
        #expect(try !tab(active).dirty && !tab(background).dirty)
    }

    /// Save As over a file that another tab has unsaved edits of.
    @Test func replacingAnotherTabKeepsTheSavedText() async throws {
        let other = try await open("a.txt", "one")
        let id = try await open("b.txt", "two")
        tabs.updateContent(id: other, content: "edits")
        #expect(await documents.save(id, as: folder.appending(path: "a.txt"), replacing: other))
        #expect(try String(contentsOf: folder.appending(path: "a.txt"), encoding: .utf8) == "two")
        #expect(tabs.tabs.map(\.id) == [id] && tabs.activeTab.title == "a.txt" && !tabs.activeTab.dirty)
    }

    /// Another file takes over the tab of a preview while that is being saved.
    @Test func lateSavesLeaveTheNextFileAlone() async throws {
        let (a, b) = (folder.appending(path: "a.txt"), folder.appending(path: "b.txt"))
        try write("one", to: "a.txt")
        try write("two", to: "b.txt")
        await documents.open([a], preview: true)
        let id = tabs.activeTabID
        let saving = Task { await documents.save(id) }
        for _ in 0..<1000 where !documents.isSaving(id) { await Task.yield() }
        // The save can't end before the next `await`.
        try #require(documents.isSaving(id))
        tabs.openLoadedFile(url: b, document: try DiskFileIO.readDocument(at: b), preview: true)
        #expect(await saving.value)
        #expect(tabs.tabs.map(\.id) == [id])
        #expect(try tab(id).title == "b.txt" && tab(id).content == "two" && !tab(id).dirty)
    }

    /// The version another app saved is only replaced once the user agrees.
    @Test func savingReportsAnotherVersionOnDisk() async throws {
        let file = folder.appending(path: "a.txt")
        try write("one", to: "a.txt")
        let version = try #require(DiskFileIO.currentVersion(of: file))
        try write("theirs", to: "a.txt")
        #expect(try await DocumentController.write("mine", encoding: .utf8, to: file, expecting: version, overwrite: false) == nil)
        #expect(try String(contentsOf: file, encoding: .utf8) == "theirs")
        #expect(try await DocumentController.write("mine", encoding: .utf8, to: file, expecting: version, overwrite: true) != nil)
        #expect(try String(contentsOf: file, encoding: .utf8) == "mine")
    }

    @Test func ownSavesDontReload() async throws {
        let id = try await open("a.txt", "one")
        tabs.updateContent(id: id, content: "mine")
        #expect(await documents.save(id))
        tabs.updateContent(id: id, content: "mine, and more")
        try await Task.sleep(for: .seconds(1))
        #expect(replacements == 0)
        #expect(try tab(id).content == "mine, and more" && tab(id).dirty)
        // Saving replaced the file, which is still followed.
        #expect(await documents.save(id))
        try write("theirs", to: "a.txt")
        #expect(await eventually { tabs.tab(id: id)?.content == "theirs" })
    }

    @Test func unsavedEditsAreKept() async throws {
        let id = try await open("a.txt", "one")
        let version = try tab(id).diskVersion
        tabs.updateContent(id: id, content: "mine")
        try write("theirs", to: "a.txt")
        try await Task.sleep(for: .milliseconds(1200))
        #expect(try tab(id).content == "mine" && tab(id).dirty)
        #expect(try tab(id).diskVersion == version, "until the user decides, saving reports the conflict")
        // Nothing is left to decide when both are the same.
        try write("mine", to: "a.txt")
        #expect(await eventually { tabs.tab(id: id)?.dirty == false })
    }

    @Test func autosaveWritesAfterAPause() async throws {
        let file = folder.appending(path: "a.txt")
        let id = try await open("a.txt", "one")
        tabs.updateContent(id: id, content: "mine")
        documents.scheduleAutosave()
        try await Task.sleep(for: .milliseconds(1500))
        #expect(try String(contentsOf: file, encoding: .utf8) == "one", "it is off by default")
        documents.autosaves = true
        #expect(await eventually { (try? String(contentsOf: file, encoding: .utf8)) == "mine" })
        #expect(await eventually { tabs.tab(id: id)?.dirty == false })
        // Closing saves the last edits without a question, which would block here.
        tabs.updateContent(id: id, content: "mine, and more")
        #expect(await documents.close([id]))
        #expect(try String(contentsOf: file, encoding: .utf8) == "mine, and more")
    }

    /// Before the change is even reported.
    @Test func autosaveNeverReplacesAnotherVersion() async throws {
        let id = try await open("a.txt", "one")
        documents.autosaves = true
        tabs.updateContent(id: id, content: "mine")
        try write("theirs", to: "a.txt")
        await documents.autosaveAll()
        tabs.updateContent(id: id, content: "mine, and more")
        await documents.autosaveAll()
        #expect(try String(contentsOf: folder.appending(path: "a.txt"), encoding: .utf8) == "theirs")
        #expect(try tab(id).content == "mine, and more" && tab(id).dirty)
    }

    @Test func autosaveNeverBringsBackADeletedFile() async throws {
        let id = try await open("a.txt", "one")
        documents.autosaves = true
        tabs.updateContent(id: id, content: "mine")
        try FileManager.default.removeItem(at: folder.appending(path: "a.txt"))
        await documents.autosaveAll()
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "a.txt").path))
        #expect(try tab(id).content == "mine" && tab(id).dirty)
    }

    @Test func deletedFilesStayOpenAndCanComeBack() async throws {
        let id = try await open("a.txt", "one")
        let file = folder.appending(path: "a.txt")
        try FileManager.default.removeItem(at: file)
        #expect(await eventually { tabs.tab(id: id)?.dirty == true })
        #expect(try tab(id).content == "one" && tab(id).fileURL?.lastPathComponent == "a.txt")
        // Without own edits it follows the file again.
        try write("two", to: "a.txt")
        #expect(await eventually { tabs.tab(id: id)?.content == "two" && tabs.tab(id: id)?.dirty == false })

        try FileManager.default.removeItem(at: file)
        #expect(await eventually { tabs.tab(id: id)?.dirty == true })
        tabs.updateContent(id: id, content: "edited since")
        try write("three", to: "a.txt")
        try await Task.sleep(for: .milliseconds(1200))
        #expect(try tab(id).content == "edited since" && tab(id).dirty)
    }

    /// The window of the notes stays open then, and they may change.
    @Test func notesThatCannotBeSavedAreNotTakenOver() throws {
        let id = UUID()
        #expect(throws: CocoaError.self) {
            try documents.addNotes([TabRecord(id: id, content: "old")], closed: ClosedTabHistory()) { throw CocoaError(.fileWriteOutOfSpace) }
        }
        #expect(tabs.tab(id: id) == nil)
        documents.addNotes([TabRecord(id: id, content: "new")], closed: ClosedTabHistory()) {}
        #expect(tabs.tab(id: id)?.content == "new")
    }

    @Test func movedFilesAreFollowed() async throws {
        let id = try await open("sub/a.txt", "one")
        try FileManager.default.moveItem(at: folder.appending(path: "sub/a.txt"), to: folder.appending(path: "b.md"))
        #expect(await eventually { tabs.tab(id: id)?.title == "b.md" })
        #expect(try !tab(id).dirty)
        try await Task.sleep(for: .milliseconds(700))
        try write("two", to: "b.md")
        #expect(await eventually { tabs.tab(id: id)?.content == "two" })

        let inFolder = try await open("sub/c.txt", "one")
        try FileManager.default.moveItem(at: folder.appending(path: "sub"), to: folder.appending(path: "renamed"))
        #expect(await eventually { tabs.tab(id: inFolder)?.filePath?.hasSuffix("renamed/c.txt") == true })
    }
}
