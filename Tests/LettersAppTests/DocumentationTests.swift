import Cocoa
import LettersCore
import Testing
@testable import Letters

@MainActor
@Suite(.serialized)
final class DocumentationTests {
    private let folder: URL
    private let file: URL
    private let tabs = TabManager()
    private let documents: DocumentController

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "letters-documentation-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appending(path: "Documentation.md")
        try Data("# Welcome".utf8).write(to: file)
        documents = DocumentController(tabs: tabs, closedTabs: ClosedTabHistory())
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    @Test func opensOnceAndIsNeverSaved() async {
        documents.openDocumentation(at: file)
        tabs.addNewTab()
        documents.openDocumentation(at: file)
        #expect(tabs.tabs.count == 2)
        #expect(tabs.activeTab.isReadOnly)
        #expect(await !documents.save(tabs.activeTabID))
        let pane = EditorPane(tab: tabs.activeTab, style: EditorStyle(font: .systemFont(ofSize: 15), contentWidth: nil, spellcheck: false), openFolder: nil, mode: .edit)
        #expect(pane.isReading)
        #expect(!pane.canToggleReading)
        await documents.close([tabs.activeTabID])
        #expect(documents.closedTabs.isEmpty)
    }

    /// An update or another place of the app must not leave an old text or a tab with unsaved changes.
    @Test func restoredTabFollowsTheApp() async throws {
        let old = TabRecord(content: "# Old", filePath: folder.appending(path: "Old/Documentation.md").path, isReadOnly: true)
        let saved = try JSONDecoder().decode(PersistedTab.self, from: JSONEncoder().encode(PersistedTab(old)))
        let tabs = TabManager(tabs: [saved.toTabRecord()])
        let documents = DocumentController(tabs: tabs, closedTabs: ClosedTabHistory())
        documents.startWatching(documentation: file)
        #expect(await eventually { tabs.activeTab.content == "# Welcome" })
        #expect(tabs.activeTab.isReadOnly)

        try FileManager.default.removeItem(at: file)
        #expect(await eventually { tabs.activeTab.diskSnapshot == nil })
        #expect(!tabs.activeTab.dirty)
    }
}
