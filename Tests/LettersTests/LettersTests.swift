import Foundation
import Testing
@testable import LettersCore

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appending(path: "letters-swift-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.resolvingSymlinksInPath()
}

private func withTempDir(_ body: (URL) throws -> Void) throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(dir)
}

private func loadedDocument(_ text: String) -> LoadedDocument {
    LoadedDocument(text: text, encoding: .utf8, version: nil)
}

// MARK: - Session format

@Test func sessionRoundTrip() throws {
    try withTempDir { dir in
        let url = dir.appending(path: "swift-session.json")
        let version = FileVersion(modificationDate: Date(timeIntervalSinceReferenceDate: 812_345_678.123_456), size: 7)
        var history = ClosedTabHistory()
        history.push(TabRecord(content: "closed draft"), index: 1)
        let original = SessionData(
            tabs: [
                PersistedTab(content: "Quick thought", dirty: true, editedAt: Date(timeIntervalSinceReferenceDate: 812_000_000.5)),
                PersistedTab(content: "# Hello", filePath: "/tmp/notes.md", dirty: true, encoding: .utf16LE, diskVersion: version),
            ],
            activeTab: 1,
            settings: Settings(theme: .dark, fontSize: 19, fontPreset: .mono, customFont: "Menlo", spellcheck: false, contentWidth: nil, glassSidebar: false, openMode: .edit),
            recentlyClosed: history,
            window: WindowState(folder: "/tmp/notes", isOpen: false, isSidebarVisible: true, frame: "0 0 900 640")
        )
        try SessionStore.save(original, to: url)

        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        #expect(json?["format"] as? String == "letters-swift")
        #expect(json?["version"] as? Int == 2)
        #expect(json?["window_frame"] == nil)

        let result = SessionStore.load(from: url)
        guard case .loaded = result.status else { Issue.record("unexpected status \(result.status)"); return }
        #expect(result.session == original)
        #expect(result.session.tabs[0].dirty == false, "scratchpads are never dirty")
        #expect(result.session.tabs[1].diskVersion == version)
        #expect(result.session.recentlyClosed.entries.first?.tab.content == "closed draft")
        for file in [url, SessionStore.backupURL(for: url)] {
            let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            #expect(permissions == 0o600, "drafts are private to the user")
        }
    }
}

@Test func sessionDecodingToleratesInvalidFields() throws {
    try withTempDir { dir in
        let url = dir.appending(path: "swift-session.json")
        try Data("""
        {
          "tabs": [{ "content": "x", "file_path": "/tmp/a b.txt ", "dirty": false }],
          "active_tab": 7,
          "settings": { "font_size": 999, "theme": "bogus" },
          "unknown_future_field": { "nested": [1, 2, 3] }
        }
        """.utf8).write(to: url)
        let result = SessionStore.load(from: url)
        guard case .loaded = result.status else { Issue.record("unexpected status \(result.status)"); return }
        let session = result.session
        #expect(session.tabs[0].filePath == "/tmp/a b.txt ", "paths are never trimmed")
        #expect(session.activeTab == 0)
        #expect(session.settings.fontSize == LettersDefaults.maxFontSize)
        #expect(session.settings.theme == .auto)

        let fresh = SessionStore.load(from: dir.appending(path: "missing.json"))
        guard case .fresh = fresh.status else { Issue.record("unexpected status \(fresh.status)"); return }
        #expect(fresh.session.tabs.count == 1)
        #expect(fresh.session.tabs[0].content.isEmpty)
    }
}

// MARK: - Session recovery

@Test func partiallyCorruptSessionKeepsValidDrafts() throws {
    try withTempDir { dir in
        let url = dir.appending(path: "swift-session.json")
        let json = """
        {"tabs": [{"content": "precious"}, null, {"content": 5}, {"dirty": false}], "active_tab": 0}
        """
        try Data(json.utf8).write(to: url)

        let result = SessionStore.load(from: url)
        guard case .recovered(let skipped) = result.status else { Issue.record("unexpected status \(result.status)"); return }
        #expect(skipped == 3)
        #expect(result.session.tabs.map(\.content) == ["precious"])
        #expect(result.isSafeToSave)
        let copy = try #require(result.damagedCopyURL)
        #expect(copy.lastPathComponent.hasPrefix("swift-session.damaged-"))
        #expect(try String(contentsOf: copy, encoding: .utf8) == json)
        #expect(try String(contentsOf: url, encoding: .utf8) == json, "load never rewrites the session")
    }
}

@Test func undecodableSessionFallsBackToBackup() throws {
    try withTempDir { dir in
        let url = dir.appending(path: "swift-session.json")
        try SessionStore.save(SessionData(tabs: [PersistedTab(content: "good draft")]), to: url)
        _ = SessionStore.load(from: url)
        try Data("{not valid json!!!".utf8).write(to: url)

        let result = SessionStore.load(from: url)
        guard case .recovered = result.status else { Issue.record("unexpected status \(result.status)"); return }
        #expect(result.session.tabs.map(\.content) == ["good draft"])
        #expect(result.damagedCopyURL != nil)

        try FileManager.default.removeItem(at: SessionStore.backupURL(for: url))
        let failed = SessionStore.load(from: url)
        guard case .failed = failed.status else { Issue.record("unexpected status \(failed.status)"); return }
        #expect(failed.session.tabs.count == 1)
        #expect(failed.isSafeToSave, "damaged file was preserved before any overwrite")
    }
}

@Test func damagedWindowAndHistoryKeepFolderAndTabs() throws {
    try withTempDir { dir in
        let url = dir.appending(path: "swift-session.json")
        try Data(#"{"tabs":[{"content":"a"}],"recently_closed":"none","window":{"folder":"/tmp/notes","is_open":"yes"}}"#.utf8).write(to: url)

        let result = SessionStore.load(from: url)
        guard case .recovered(1) = result.status else { Issue.record("unexpected status \(result.status)"); return }
        #expect(result.session.tabs.map(\.content) == ["a"])
        #expect(result.session.window == WindowState(folder: "/tmp/notes"))
        #expect(result.damagedCopyURL != nil)
    }
}

@Test func sessionWithoutTabsFallsBackToBackup() throws {
    try withTempDir { dir in
        let url = dir.appending(path: "swift-session.json")
        let backup = SessionStore.backupURL(for: url)
        try SessionStore.save(SessionData(tabs: [PersistedTab(content: "draft")]), to: url)
        _ = SessionStore.load(from: url)
        let good = try Data(contentsOf: backup)

        for json in ["{}", #"{"tabs":null}"#, #"{"tabs":[]}"#, #"{"tabs":[5]}"#] {
            try Data(json.utf8).write(to: url)
            let result = SessionStore.load(from: url)
            guard case .recovered = result.status else { Issue.record("\(json): unexpected status \(result.status)"); continue }
            #expect(result.session.tabs.map(\.content) == ["draft"], "\(json)")
            #expect(result.damagedCopyURL != nil)
            #expect(try Data(contentsOf: backup) == good, "the backup is never replaced by a damaged session")
        }
    }
}

@Test func missingSessionIsRestoredFromBackup() throws {
    try withTempDir { dir in
        let url = dir.appending(path: "swift-session.json")
        try SessionStore.save(SessionData(tabs: [PersistedTab(content: "draft")]), to: url)
        _ = SessionStore.load(from: url)
        try FileManager.default.removeItem(at: url)

        let result = SessionStore.load(from: url)
        guard case .recovered = result.status else { Issue.record("unexpected status \(result.status)"); return }
        #expect(result.session.tabs.map(\.content) == ["draft"])
        #expect(result.isSafeToSave)
    }
}

// MARK: - Document I/O

@Test func encodingsRoundTripInTheirOriginalEncoding() throws {
    try withTempDir { dir in
        let text = "café 👋🏽\nzweite Zeile"
        let cases: [(TextEncoding, Data)] = [
            (.utf8, Data(text.utf8)),
            (.utf8BOM, Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)),
            (.utf16LE, Data([0xFF, 0xFE]) + (text.data(using: .utf16LittleEndian) ?? Data())),
            (.utf16BE, Data([0xFE, 0xFF]) + (text.data(using: .utf16BigEndian) ?? Data())),
        ]
        for (encoding, expected) in cases {
            let url = dir.appending(path: "\(encoding.rawValue).txt")
            try expected.write(to: url)
            let document = try DiskFileIO.readDocument(at: url)
            #expect(document.text == text)
            #expect(document.encoding == encoding)
            #expect(document.version == DiskFileIO.currentVersion(of: url))

            try DiskFileIO.writeDocument(document.text, encoding: document.encoding, to: url)
            #expect(try Data(contentsOf: url) == expected, "\(encoding) must be written back unchanged")
        }
    }
}

@Test func unsupportedEncodingsAndBinaryFilesAreRejected() throws {
    try withTempDir { dir in
        func read(_ bytes: [UInt8]) throws -> LoadedDocument {
            let url = dir.appending(path: UUID().uuidString)
            try Data(bytes).write(to: url)
            return try DiskFileIO.readDocument(at: url)
        }
        #expect(throws: DocumentError.unsupportedEncoding) { try read([0x63, 0x61, 0x66, 0xE9]) }
        #expect(throws: DocumentError.unsupportedEncoding) { try read([0xC3, 0x28]) }
        #expect(throws: DocumentError.binaryContent) { try read([0x89, 0x50, 0x4E, 0x47, 0x00, 0x00]) }
        #expect(throws: DocumentError.binaryContent) { try read([0x61, 0x00, 0x62]) }
        #expect(throws: DocumentError.unsupportedEncoding) { try read([0xFF, 0xFE, 0x61, 0x00, 0x62]) }
        #expect(throws: DocumentError.unsupportedEncoding) { try read([0xFE, 0xFF, 0x00, 0x61, 0x62]) }
        let empty = try read([])
        #expect(empty.text.isEmpty)
        #expect(DocumentError.unsupportedEncoding.localizedDescription == "Letters can only open UTF-8 or UTF-16 plain-text files.")
    }
}

@Test func savingThroughASymlinkKeepsTheLink() throws {
    try withTempDir { dir in
        let target = dir.appending(path: "target.txt")
        let link = dir.appending(path: "link.txt")
        try DiskFileIO.writeDocument("original", encoding: .utf8, to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let tab = TabRecord(url: link, document: try DiskFileIO.readDocument(at: link))
        #expect(tab.diskVersion == DiskFileIO.currentVersion(of: target))

        let version = try DiskFileIO.writeDocument("edited", encoding: .utf8, to: try #require(tab.fileURL))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
        #expect(try String(contentsOf: target, encoding: .utf8) == "edited")
        #expect(DiskFileIO.currentVersion(of: link) == version, "the next save sees no conflict")
    }
}

@Test func savingThroughALinkToAMissingFileKeepsTheLink() throws {
    try withTempDir { dir in
        let links = ["a.txt": "b.txt", "b.txt": "files/note.txt", "circle.txt": "circle.txt"]
        for (name, destination) in links {
            try FileManager.default.createSymbolicLink(atPath: dir.appending(path: name).path, withDestinationPath: destination)
        }
        let link = dir.appending(path: "a.txt")
        // Otherwise saving would report a conflict.
        #expect(DiskFileIO.currentVersion(of: link) == nil)
        #expect(DiskFileIO.currentVersion(of: dir.appending(path: "circle.txt")) == nil)
        #expect(throws: DocumentError.folderMissing) { try DiskFileIO.writeDocument("x", encoding: .utf8, to: link) }
        #expect(throws: POSIXError.self) { try DiskFileIO.writeDocument("x", encoding: .utf8, to: dir.appending(path: "circle.txt")) }

        try FileManager.default.createDirectory(at: dir.appending(path: "files"), withIntermediateDirectories: true)
        let version = try DiskFileIO.writeDocument("x", encoding: .utf8, to: link)
        #expect(try String(contentsOf: dir.appending(path: "files/note.txt"), encoding: .utf8) == "x")
        #expect(DiskFileIO.currentVersion(of: link) == version)
        for (name, destination) in links {
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: dir.appending(path: name).path) == destination)
        }
    }
}

@Test func savingKeepsFileMetadata() throws {
    try withTempDir { dir in
        let url = dir.appending(path: "tagged.txt")
        try DiskFileIO.writeDocument("a", encoding: .utf8, to: url)
        let created = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.creationDate: created, .posixPermissions: 0o640], ofItemAtPath: url.path)
        #expect(setxattr(url.path, "com.example.tag", "x", 1, 0, 0) == 0)

        let before = DiskFileIO.currentVersion(of: url)
        let after = try DiskFileIO.writeDocument("b", encoding: .utf8, to: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == "b")
        #expect(after != before, "the save is visible as a new version")
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attributes[.creationDate] as? Date == created)
        #expect(attributes[.posixPermissions] as? Int == 0o640)
        #expect(getxattr(url.path, "com.example.tag", nil, 0, 0, 0) == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["tagged.txt"])
    }
}

// MARK: - Safety

@Test func sessionAutosaveNeverOverwritesDiskFile() throws {
    try withTempDir { dir in
        let diskURL = dir.appending(path: "important.txt")
        let original = "Original content on disk — MUST NOT BE OVERWRITTEN"
        try DiskFileIO.writeDocument(original, encoding: .utf8, to: diskURL)
        let sessionURL = dir.appending(path: "swift-session.json")

        let manager = TabManager()
        manager.openLoadedFile(url: diskURL, document: try DiskFileIO.readDocument(at: diskURL))
        let id = manager.activeTabID
        #expect(!manager.activeTab.dirty)
        #expect(manager.activeTab.title == "important.txt")

        let unsaved = "Original content on disk — EDITED IN MEMORY ONLY"
        manager.updateContent(id: id, content: unsaved)
        #expect(manager.activeTab.dirty)

        let snapshot = SessionData.fromState(
            tabs: manager.tabs, activeIndex: manager.activeIndex, settings: Settings(), recentlyClosed: ClosedTabHistory()
        )
        try SessionStore.save(snapshot, to: sessionURL)
        #expect(try DiskFileIO.readDocument(at: diskURL).text == original, "session autosave must never touch the disk file")

        let restored = SessionStore.load(from: sessionURL).session
        #expect(restored.tabs[0].content == unsaved)
        #expect(restored.tabs[0].dirty)

        manager.updateContent(id: id, content: original)
        #expect(!manager.activeTab.dirty, "undo back to the disk snapshot clears dirty")

        manager.updateContent(id: id, content: unsaved)
        let version = try DiskFileIO.writeDocument(manager.activeTab.content, encoding: manager.activeTab.encoding, to: diskURL)
        manager.markTabSaved(id: id, url: diskURL, version: version, encoding: .utf8)
        #expect(!manager.activeTab.dirty)
        #expect(try DiskFileIO.readDocument(at: diskURL).text == unsaved)
    }
}

@Test func editsDuringSaveStayDirty() {
    let manager = TabManager()
    let url = URL(fileURLWithPath: "/tmp/letters-revision.txt")
    manager.openLoadedFile(url: url, document: loadedDocument("v1"))
    let id = manager.activeTabID
    manager.updateContent(id: id, content: "v2")
    manager.updateContent(id: id, content: "v3")
    manager.markTabSaved(id: id, url: url, version: nil, encoding: .utf8, content: "v2")
    #expect(manager.activeTab.dirty)
    #expect(manager.activeTab.diskSnapshot == "v2")
}

// MARK: - File identity

@Test func trailingWhitespaceFilenamesStayDistinct() throws {
    try withTempDir { dir in
        let plain = dir.appending(path: "note.txt")
        let spaced = dir.appending(path: "note.txt ")
        try DiskFileIO.writeDocument("plain", encoding: .utf8, to: plain)
        try DiskFileIO.writeDocument("spaced", encoding: .utf8, to: spaced)

        let manager = TabManager()
        manager.openLoadedFile(url: spaced, document: try DiskFileIO.readDocument(at: spaced))
        guard case .appended = manager.openLoadedFile(url: plain, document: try DiskFileIO.readDocument(at: plain)) else {
            Issue.record("a sibling without the trailing space is a different file")
            return
        }
        #expect(manager.tabs.map(\.filePath) == [spaced.path, plain.path])
        #expect(manager.tabs[0].filePath?.hasSuffix("note.txt ") == true)
        #expect(manager.indexOfTab(linkedTo: spaced) == 0)
        #expect(manager.indexOfTab(linkedTo: plain) == 1)

        let session = SessionData.fromState(tabs: manager.tabs, activeIndex: 0, settings: Settings(), recentlyClosed: ClosedTabHistory())
        let url = dir.appending(path: "swift-session.json")
        try SessionStore.save(session, to: url)
        #expect(SessionStore.load(from: url).session.tabs[0].filePath == spaced.path)
    }
}

@Test func saveAsDestinationOpenInAnotherTabIsDetected() throws {
    try withTempDir { dir in
        let target = dir.appending(path: "shared.txt")
        try DiskFileIO.writeDocument("a", encoding: .utf8, to: target)
        let link = dir.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let manager = TabManager()
        manager.openLoadedFile(url: target, document: try DiskFileIO.readDocument(at: target))
        let owner = manager.activeTabID
        let other = manager.addNewTab().id

        let aliases = [target, link, dir.appending(path: "sub/../shared.txt"), dir.appending(path: "./shared.txt")]
        for alias in aliases {
            #expect(manager.indexOfTab(linkedTo: alias, excluding: other) == 0, "\(alias.path)")
            #expect(manager.indexOfTab(linkedTo: alias, excluding: owner) == nil)
        }
        guard case .alreadyOpen(0) = manager.openLoadedFile(url: link, document: loadedDocument("a")) else {
            Issue.record("opening through a symlink must find the open tab")
            return
        }
        #expect(manager.tabs.count == 2)
    }
}

// MARK: - Closing tabs

@Test func closedDraftsAreNeverEvictedAndReopen() throws {
    var history = ClosedTabHistory()
    history.push(TabRecord(), index: 0)
    #expect(history.isEmpty, "empty scratchpads are not remembered")

    for i in 0..<25 {
        history.push(TabRecord(content: "text \(i)"), index: i)
    }
    #expect(history.entries.count == 25, "closed drafts are only kept here, so they are never evicted")

    let file = TabRecord(url: URL(fileURLWithPath: "/tmp/ref.txt"), document: loadedDocument("big file contents"))
    history.push(file, index: 3)
    let poppedFile = history.popLast()
    let fileEntry = try #require(poppedFile)
    #expect(fileEntry.isFileReference)
    #expect(fileEntry.tab.content.isEmpty, "disk files are stored as a path reference")
    #expect(fileEntry.tab.filePath == "/tmp/ref.txt")

    let manager = TabManager(tabs: [TabRecord(content: "a"), TabRecord(content: "b")])
    let popped = history.popLast()
    let entry = try #require(popped)
    #expect(!entry.isFileReference)
    manager.insert(entry.tab.toTabRecord(), at: entry.index)
    #expect(manager.tabs.count == 3)
    #expect(manager.activeIndex == 2, "index is clamped")
    #expect(manager.activeTab.content == "text 24")

    let session = SessionData(recentlyClosed: history)
    let decoded = try JSONDecoder().decode(SessionData.self, from: JSONEncoder().encode(session))
    #expect(decoded.recentlyClosed == history)
}

@Test func closedFileReferencesAreEvictedBeforeDrafts() {
    var history = ClosedTabHistory()
    history.push(TabRecord(content: "precious draft"), index: 0)
    for i in 0..<(ClosedTabHistory.limit + 5) {
        history.push(TabRecord(url: URL(fileURLWithPath: "/tmp/f\(i).txt"), document: loadedDocument("x")), index: 0)
    }
    #expect(history.entries.first?.tab.content == "precious draft")
    #expect(history.entries.filter(\.isFileReference).count == ClosedTabHistory.limit)
    #expect(history.entries.last?.tab.filePath == "/tmp/f24.txt", "the oldest file references go first")
}

@Test func fileReturningChangedAfterBeingMissingIsAConflict() throws {
    try withTempDir { dir in
        let url = dir.appending(path: "gone.txt")
        let version = try DiskFileIO.writeDocument("original", encoding: .utf8, to: url)
        var tab = TabRecord(url: url, document: try DiskFileIO.readDocument(at: url))
        try FileManager.default.removeItem(at: url)
        tab.markDiskFileMissing()

        let session = SessionData.fromState(tabs: [tab], activeIndex: 0, settings: Settings(), recentlyClosed: ClosedTabHistory())
        let restored = try JSONDecoder().decode(SessionData.self, from: JSONEncoder().encode(session)).toTabRecords()[0]
        try Data("written elsewhere".utf8).write(to: url)
        #expect(restored.dirty && restored.content == "original")
        #expect(restored.diskVersion == version, "the last known version survives, so the new file is not adopted")
        #expect(DiskFileIO.currentVersion(of: url) != restored.diskVersion, "saving reports a conflict")
    }
}

@Test func previewsReuseOneTabUntilKept() {
    func url(_ name: String) -> URL { URL(filePath: "/tmp/letters-preview/\(name)") }
    let manager = TabManager(tabs: [TabRecord(content: "draft")])
    #expect(manager.openLoadedFile(url: url("a"), document: loadedDocument("a"), preview: true) == .appended)
    let id = manager.activeTabID
    #expect(manager.openLoadedFile(url: url("b"), document: loadedDocument("b"), preview: true) == .reused(id: id))
    #expect(manager.tabs.map(\.content) == ["draft", "b"])

    // Editing keeps the tab, so the next preview can't replace the edit.
    manager.updateContent(id: id, content: "b, edited")
    #expect(manager.openLoadedFile(url: url("c"), document: loadedDocument("c"), preview: true) == .appended)
    #expect(manager.tabs.map(\.content) == ["draft", "b, edited", "c"])

    // So does opening the file for good.
    #expect(manager.openLoadedFile(url: url("c"), document: loadedDocument("c")) == .alreadyOpen(index: 2))
    #expect(manager.openLoadedFile(url: url("d"), document: loadedDocument("d"), preview: true) == .appended)
}

// MARK: - Folders

@Test func everyFolderHasItsOwnSession() throws {
    try withTempDir { dir in
        let folders = ["a", "b"].map { dir.appending(path: $0, directoryHint: .isDirectory) }
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = SessionStore.sessionURL(forFolder: folder, in: dir)
            #expect(url == SessionStore.sessionURL(forFolder: URL(filePath: folder.path), in: dir))
            try SessionStore.save(SessionData(window: WindowState(folder: folder.path)), to: url)
            _ = SessionStore.load(from: url)
        }
        #expect(SessionStore.folderSessionURLs(in: dir).count == 2, "backups are not sessions")

        let removed = SessionStore.sessionURL(forFolder: folders[0], in: dir)
        SessionStore.remove(at: removed)
        #expect(SessionStore.folderSessionURLs(in: dir).map(\.lastPathComponent) == [SessionStore.sessionURL(forFolder: folders[1], in: dir).lastPathComponent])
        guard case .fresh = SessionStore.load(from: removed).status else { Issue.record("the backup came back"); return }
    }
}

@Test func windowsWithoutAFolderHaveTheirOwnSessions() throws {
    try withTempDir { dir in
        let urls = [SessionStore.newWindowSessionURL(in: dir), SessionStore.newWindowSessionURL(in: dir)]
        for url in urls {
            try SessionStore.save(SessionData(tabs: [PersistedTab(content: "note")]), to: url)
            _ = SessionStore.load(from: url)
        }
        #expect(Set(SessionStore.windowSessionURLs(in: dir).map(\.lastPathComponent)) == Set(urls.map(\.lastPathComponent)), "backups are not sessions")
        #expect(SessionStore.folderSessionURLs(in: dir).isEmpty)
    }
}

/// Closing a window moves its notes. A second try, after saving them failed, must not add them again.
@Test func notesMoveToAnotherWindowOnce() {
    let manager = TabManager(tabs: [TabRecord(content: "a"), TabRecord(content: "b")], activeIndex: 1)
    let note = TabRecord(content: "note")
    var history = ClosedTabHistory(), other = ClosedTabHistory()
    history.push(TabRecord(content: "own"), index: 0)
    other.push(TabRecord(content: "closed note"), index: 0)
    other.push(PersistedTab(content: "saved", filePath: "/tmp/a").toTabRecord(), index: 0)
    for _ in 0..<2 {
        manager.append([note])
        history.addDrafts(from: other)
    }
    #expect(manager.tabs.map(\.content) == ["a", "b", "note"])
    #expect(manager.activeIndex == 1)
    #expect(history.entries.map(\.tab.content) == ["closed note", "own"])
}

@Test func draftsAreFoundInSessions() {
    var history = ClosedTabHistory()
    #expect(!SessionData(tabs: [PersistedTab(content: "saved", filePath: "/tmp/a"), PersistedTab()]).hasDrafts)
    #expect(SessionData(tabs: [PersistedTab(content: "note")]).hasDrafts)
    #expect(SessionData(tabs: [PersistedTab(content: "edited", filePath: "/tmp/a", dirty: true)]).hasDrafts)
    history.push(TabRecord(content: "closed draft"), index: 0)
    #expect(SessionData(recentlyClosed: history).hasDrafts)
}

// MARK: - Markdown

/// AppKit crashes when it draws an image whose size isn't finite.
@Test func imageSizesAreLimited() {
    let huge = String(repeating: "9", count: 400)
    let spans = MarkdownDocument.parse("<img src=\"a.png\" width=\"\(huge)\" height=\"\(huge)%\">")[0].spans
    #expect(spans.map(\.imageWidth) == [.points(10_000)] && spans.map(\.imageHeight) == [.fraction(1)])
}

@Test func hugeListNumbersInHTMLAreFine() {
    let blocks = MarkdownDocument.parse("<ol start=\"\(Int.max)\"><li>a</li><li>b</li></ol>")
    #expect(blocks.map { $0.spans.map(\.text) } == [["a"], ["b"]])
}

/// Each of these took many seconds or minutes, or would have.
@Test(arguments: [
    String(repeating: "<ul>a", count: 12_000), String(repeating: "<b>a", count: 15_000),
    String(repeating: "<a ", count: 20_000), String(repeating: "<a \"", count: 15_000), "<a \"" + String(repeating: "<a '", count: 15_000),
    "<" + String(repeating: "a", count: 60_000), "<a " + String(repeating: "x", count: 60_000) + ">",
])
func brokenTagsAreReadQuickly(html: String) {
    let start = ContinuousClock.now
    _ = MarkdownDocument.parse("<div>" + html)
    #expect(ContinuousClock.now - start < .seconds(5))
}

@Test func brokenMathIsReadQuickly() {
    let inputs = [
        "$" + String(repeating: "<!--", count: 12_500),
        "$" + String(repeating: "<a ", count: 12_500),
        "$" + String(repeating: "](", count: 12_500),
        "$" + String(repeating: "`", count: 12_500),
        String(repeating: "$`", count: 12_500),
        String(repeating: "${", count: 10_000),
    ]
    for input in inputs {
        let start = ContinuousClock.now
        _ = MarkdownDocument.parse(input)
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}

@Test func indentingSkipsBlankLines() {
    let indent = CodeIndentation(of: "  a", fallback: "    ")
    #expect(indent.indented("a\n\nb") == "  a\n\n  b")
    #expect(indent.indented("a\r\n\r\nb") == "  a\r\n\r\n  b")
    #expect(indent.indented("a\r\rb") == "  a\r\r  b")
}

@Test func unclosedHTMLDoesNotSwallowTheText() {
    let blocks = MarkdownDocument.parse("<p align=\"center\">\n<b>Logo\n\nText\n\n<table><tr><td>\n\ncell <\n")
    #expect(blocks.first?.spans.map(\.text) == ["Logo"])
    #expect(blocks[1].spans == [MarkdownSpan(text: "Text")])
    #expect(blocks[1].alignment == .left)
    guard case .table(let table)? = blocks.last?.kind else { Issue.record("no table"); return }
    #expect(table.rows.last?.first?.map(\.text).joined() == "cell <")
}

@Test func markdownReadsMathLikeGitHub() {
    func formulas(_ source: String) -> [String] {
        MarkdownDocument.parse(source).flatMap { block -> [MarkdownSpan] in
            if case .table(let table) = block.kind { table.rows.flatMap { $0.flatMap { $0 } } } else { block.spans }
        }.compactMap { span in span.math.map { ($0.isDisplay ? "D:" : "") + $0.latex } }
    }
    #expect(formulas(#"Let $a_1 * b_2 * \{c\}$ and **$x$**, ($y$)-axis, $`z$`$."#) == [#"a_1 * b_2 * \{c\}"#, "x", "y", "z$"])
    #expect(formulas(#"$f(x) = \text{if $x$ > 0}$"#) == [#"f(x) = \text{if $x$ > 0}"#])
    #expect(formulas("| $a$ | $b \\| c$ |\n|---|---|\n| $5 | 10$ |") == ["a", "b | c"])
    #expect(formulas("> $$\n> a\n> $$\n> b\n\n- $$c$$") == ["D:a", "D:c"])
    #expect(formulas("```math\n\\frac{1}{2}\n```") == [#"D:\frac{1}{2}"#])

    let texts = [
        "It costs $5 and $10, or US$5 to $10.", "$5-$10, **$5**, **$10**, $HOME/$USER and $ x $", #"\$x\$ and $x\$"#,
        "- costs $5\n- costs 10$", "`$x$` and ``a ` $y$``", "```sh\necho $a$ $$b$$\n```", "Text\n\n    $x$ code",
        "[a](b$c$) https://example.com/$x$/", "one $$\n\ntwo $$", "<pre>$x$</pre>", "$$$ $$$",
    ]
    for text in texts {
        #expect(formulas(text) == [], "\(text)")
        #expect(MarkdownDocument.parse(text).flatMap(\.spans).allSatisfy { !$0.text.contains("\u{10F8A0}") }, "\(text)")
    }
    #expect(MarkdownDocument.parse("Text\n\n    $x$ code").last?.spans.first?.text == "$x$ code")
    #expect(MarkdownDocument.parse("Text\n\n    $`x`$\n    $$\n    a\n    $$").last?.spans.first?.text == "$`x`$\n$$\na\n$$")

    // Multiline formulas stay in one paragraph and preserve emphasis and line numbers.
    let multiline = MarkdownDocument.parse("**bold $a\nb\nc$ more**\n\nNext")
    #expect(multiline.count == 2)
    #expect(multiline[0].spans.allSatisfy { $0.style.contains(.bold) })
    #expect(multiline[1].line == 5)

    // Front matter offsets display math line numbers, and HTML blocks report their start line and unescaped alt text.
    let withMeta = MarkdownDocument.parse("---\ntitle: t\n---\n\n$$\nx\n$$\n\n<p>\nfirst\nsecond\n</p>\n<img src=\"a.png\" alt=\"A &amp; B\">")
    #expect(withMeta.first { $0.kind == .math }?.line == 5)
    #expect(withMeta.first { $0.spans.first?.text == "first second" }?.line == 10)
    #expect(withMeta.last?.spans.first?.text == "A & B")
}

// MARK: - Renaming files

@Test func openFilesFollowRenames() throws {
    try withTempDir { dir in
        let folder = dir.appending(path: "old", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "sub"), withIntermediateDirectories: true)
        let file = folder.appending(path: "sub/a.md")
        let neighbor = dir.appending(path: "older.md")
        for url in [file, neighbor] { try Data("text".utf8).write(to: url) }
        let link = dir.appending(path: "link", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)

        let tabs = TabManager()
        for url in [file, neighbor, link.appending(path: "sub/a.md")] {
            tabs.append([TabRecord(url: url, document: try DiskFileIO.readDocument(at: url))])
        }
        let id = tabs.tabs[1].id
        tabs.updateContent(id: id, content: "edited")
        var history = ClosedTabHistory()
        history.push(tabs.tabs[1], index: 1)

        try DiskFileIO.rename(folder, to: "new")
        #expect(tabs.followRename(of: folder, to: "new"))
        history.followRename(of: folder, to: "new")
        let renamed = dir.appending(path: "new/sub/a.md").path
        #expect(tabs.tab(id: id)?.filePath == renamed)
        #expect(tabs.tab(id: id)?.dirty == true)
        #expect(tabs.tab(id: id)?.content == "edited")
        #expect(DiskFileIO.currentVersion(of: URL(fileURLWithPath: renamed)) == tabs.tab(id: id)?.diskVersion, "saving is no conflict")
        #expect(history.entries.first?.tab.filePath == renamed)
        #expect(tabs.tabs[2].filePath == neighbor.path)
        #expect(!tabs.followRename(of: folder, to: "other"))

        // The link is renamed, not the folder it points to.
        try DiskFileIO.rename(link, to: "link2")
        #expect(tabs.followRename(of: link, to: "link2"))
        #expect(tabs.tabs[3].filePath == dir.appending(path: "link2/sub/a.md").path)
        #expect(tabs.tab(id: id)?.filePath == renamed)
    }
}

@Test func renamingNeverReplacesAFile() throws {
    try withTempDir { dir in
        let (a, b) = (dir.appending(path: "a.md"), dir.appending(path: "b.md"))
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
        #expect(throws: FileNameError.taken("b.md")) { try DiskFileIO.rename(a, to: "b.md") }
        #expect(throws: FileNameError.separator) { try DiskFileIO.rename(a, to: "../c.md") }
        #expect(throws: FileNameError.leadingDot) { try DiskFileIO.rename(a, to: ".c.md") }
        #expect(throws: FileNameError.invalid) { try DiskFileIO.rename(a, to: String(repeating: "n", count: 300)) }
        #expect(try Data(contentsOf: b) == Data("b".utf8))
        try DiskFileIO.rename(a, to: "A.md")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["A.md", "b.md"])
    }
}

@Test func draftsOfAClosedFolderFollowItsRename() throws {
    try withTempDir { dir in
        let folder = dir.appending(path: "old", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sessions = dir.appending(path: "sessions", directoryHint: .isDirectory)
        let old = SessionStore.sessionURL(forFolder: folder, in: sessions)
        try SessionStore.save(SessionData(tabs: [PersistedTab(content: "note")], window: WindowState(folder: folder.path, isOpen: false)), to: old)

        try DiskFileIO.rename(folder, to: "new")
        SessionStore.followRename(of: folder, to: "new", in: sessions)
        let new = SessionStore.sessionURL(forFolder: dir.appending(path: "new"), in: sessions)
        let session = SessionStore.load(from: new).session
        #expect(session.tabs.map(\.content) == ["note"])
        #expect(session.window.folder == dir.appending(path: "new").path)
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }
}

@Test func draftsOfAClosedFolderFollowItsMove() throws {
    try withTempDir { dir in
        let folder = dir.appending(path: "origin/notes", directoryHint: .isDirectory)
        let destinationParent = dir.appending(path: "elsewhere", directoryHint: .isDirectory)
        let moved = destinationParent.appending(path: "renamed", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationParent, withIntermediateDirectories: true)
        let sessions = dir.appending(path: "sessions", directoryHint: .isDirectory)
        let bookmark = try folder.bookmarkData()
        let old = SessionStore.sessionURL(forFolder: folder, in: sessions)
        try SessionStore.save(
            SessionData(tabs: [PersistedTab(content: "draft")], window: WindowState(folder: folder.path, folderBookmark: bookmark, isOpen: false)),
            to: old
        )

        try FileManager.default.moveItem(at: folder, to: moved)
        let found = SessionStore.locateFolderSession(for: moved, in: sessions)
        #expect(found == SessionStore.sessionURL(forFolder: moved, in: sessions))
        let loaded = SessionStore.load(from: found).session
        #expect(loaded.tabs.map(\.content) == ["draft"])
        #expect(loaded.window.folder == moved.path)
        #expect(!FileManager.default.fileExists(atPath: old.path))
    }
}

// MARK: - Images

@Test func imageTabsAreNeverDirtyOrMistakenForText() throws {
    try withTempDir { dir in
        let png = dir.appending(path: "a.png")
        try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")).write(to: png)
        let document = try DiskFileIO.readDocument(at: png)
        #expect(document.isImage)

        // Renamed to a text file and restored, it stays an image: as empty text it could be saved over the file.
        let tabs = TabManager()
        tabs.openLoadedFile(url: png, document: document)
        try DiskFileIO.rename(png, to: "a.txt")
        #expect(tabs.followRename(of: png, to: "a.txt"))
        let encoded = try JSONEncoder().encode(PersistedTab(tabs.activeTab))
        var restored = try JSONDecoder().decode(PersistedTab.self, from: encoded).toTabRecord()
        #expect(restored.isImage)
        restored.markDiskFileMissing()
        #expect(!restored.dirty)

        let damaged = dir.appending(path: "b.png")
        try Data("text".utf8).write(to: damaged)
        #expect(throws: DocumentError.unreadableImage) { try DiskFileIO.readDocument(at: damaged) }
        let svg = dir.appending(path: "c.svg")
        try Data("<svg/>".utf8).write(to: svg)
        #expect(try DiskFileIO.readDocument(at: svg).text == "<svg/>")

        // Keeping edits when a text file is replaced by an image preserves the edits and dirty state.
        var textTab = TabRecord(url: png, document: loadedDocument("original"))
        textTab.updateContent("edited text")
        textTab.updateDiskBaseline(from: document)
        #expect(!textTab.isImage)
        #expect(textTab.dirty)
        #expect(textTab.content == "edited text")
    }
}
