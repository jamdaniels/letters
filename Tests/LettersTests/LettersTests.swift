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

// MARK: - Find

@Test func findMatchIndicesOverlappingARange() {
    let result = FindEngine.search(in: "abc abc abc abc", query: "abc")
    #expect(result.matchIndices(overlapping: NSRange(location: 0, length: 15)) == 0..<4)
    #expect(result.matchIndices(overlapping: NSRange(location: 5, length: 4)) == 1..<3, "partial overlaps count")
    #expect(result.matchIndices(overlapping: NSRange(location: 3, length: 1)).isEmpty)
    #expect(result.matchIndices(overlapping: NSRange(location: 15, length: 0)).isEmpty)
    #expect(FindResult.empty.matchIndices(overlapping: NSRange(location: 0, length: 5)).isEmpty)
}

@Test func findEngineCaseInsensitiveAndUnicode() {
    let text = "Letters makes letters fast. Café and CAFÉ are equal. 👋🏽 Letters!"
    let ns = text as NSString
    let matches = FindEngine.findMatches(in: text, query: "letters")
    #expect(matches.count == 3)
    #expect(matches.allSatisfy { ns.substring(with: $0).lowercased() == "letters" })

    let cafe = FindEngine.findMatches(in: text, query: "café")
    #expect(cafe.map(ns.substring(with:)) == ["Café", "CAFÉ"])
}

@Test func findEngineWrapNavigationAndCounterLabels() {
    let text = "alpha beta ALPHA gamma alpha"
    let empty = FindEngine.search(in: text, query: "")
    #expect(empty.matches.isEmpty)
    #expect(empty.counterLabel == "")

    let zero = FindEngine.search(in: text, query: "delta")
    #expect(zero.matches.isEmpty)
    #expect(zero.activeIndex == nil)
    #expect(zero.counterLabel == "0 matches")

    var res = FindEngine.search(in: text, query: "alpha", preferredCaretLocation: 0)
    #expect(res.matches.count == 3)
    #expect(res.activeIndex == 0)
    #expect(res.counterLabel == "1 / 3")
    res = FindEngine.step(result: res, forward: true)
    #expect(res.counterLabel == "2 / 3")
    res = FindEngine.step(result: res, forward: true)
    #expect(res.counterLabel == "3 / 3")
    res = FindEngine.step(result: res, forward: true)
    #expect(res.activeIndex == 0, "forward wrap")
    res = FindEngine.step(result: res, forward: false)
    #expect(res.activeIndex == 2, "backward wrap")

    #expect(FindEngine.search(in: text, query: "alpha", preferredCaretLocation: 7).activeIndex == 1)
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

@Test func outOfRangeFontSizeDoesNotCrash() throws {
    let settings = try JSONDecoder().decode(Settings.self, from: Data(#"{"font_size": 1e300, "theme": "dark"}"#.utf8))
    #expect(settings == Settings(theme: .dark))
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

@Test func malformedHistoryEntriesCountAsDamage() throws {
    try withTempDir { dir in
        let url = dir.appending(path: "swift-session.json")
        let json = #"{"tabs":[{"content":"a"}],"recently_closed":[{"tab":{"content":"kept draft"},"index":0},{"tab":{"content":"closed draft"},"index":"zero"}]}"#
        try Data(json.utf8).write(to: url)

        let result = SessionStore.load(from: url)
        guard case .recovered(1) = result.status else { Issue.record("unexpected status \(result.status)"); return }
        #expect(result.session.recentlyClosed.entries.map(\.tab.content) == ["kept draft"])
        let copy = try #require(result.damagedCopyURL)
        #expect(try String(contentsOf: copy, encoding: .utf8) == json)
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
        for encoding in [TextEncoding.utf8, .utf8BOM, .utf16LE, .utf16BE] {
            let url = dir.appending(path: "\(encoding.rawValue).txt")
            let bytes = DiskFileIO.encode(text, as: encoding)
            try bytes.write(to: url)
            let document = try DiskFileIO.readDocument(at: url)
            #expect(document.text == text)
            #expect(document.encoding == encoding)
            #expect(document.version == DiskFileIO.currentVersion(of: url))

            try DiskFileIO.writeDocument(document.text, encoding: document.encoding, to: url)
            #expect(try Data(contentsOf: url) == bytes, "\(encoding) must be written back unchanged")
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

@Test func externalChangesAreDetectedViaFileVersion() throws {
    try withTempDir { dir in
        let url = dir.appending(path: "notes.txt")
        let saved = try DiskFileIO.writeDocument("first", encoding: .utf8, to: url)
        let manager = TabManager()
        manager.openLoadedFile(url: url, document: try DiskFileIO.readDocument(at: url))
        #expect(manager.activeTab.diskVersion == saved)

        // Persist, then the file changes while Letters is not running.
        let session = SessionData.fromState(
            tabs: manager.tabs, activeIndex: manager.activeIndex, settings: Settings(), recentlyClosed: ClosedTabHistory()
        )
        try Data("changed elsewhere".utf8).write(to: url)
        let restored = session.toTabRecords()[0]
        #expect(restored.content == "first", "restoring never reads the disk")
        #expect(restored.diskVersion != DiskFileIO.currentVersion(of: url))

        // Explicitly reopening an open file does not touch the tab; the app reloads it.
        guard case .alreadyOpen(0) = manager.openLoadedFile(url: url, document: try DiskFileIO.readDocument(at: url)) else {
            Issue.record("expected alreadyOpen")
            return
        }
        #expect(manager.activeTab.content == "first")
        manager.reloadTab(id: manager.activeTabID, from: try DiskFileIO.readDocument(at: url))
        #expect(manager.activeTab.content == "changed elsewhere")
        #expect(!manager.activeTab.dirty)
        #expect(manager.activeTab.diskVersion == DiskFileIO.currentVersion(of: url))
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

@Test func suggestedSaveFilenames() {
    let names = ["", "Notes\nmore", "Version 1.2", "12/21 at 10:30", "Buy milk.", "..."].map { TabRecord(content: $0).suggestedSaveFilename }
    #expect(names == ["Untitled.txt", "Notes.txt", "Version 1.2.txt", "12-21 at 10-30.txt", "Buy milk.txt", "Untitled.txt"])
    #expect(TabRecord(content: "x", filePath: "/tmp/todo.md").suggestedSaveFilename == "todo.md")
}

@Test func savingIntoARemovedFolderFails() throws {
    try withTempDir { dir in
        let url = dir.appending(path: "gone/notes.txt")
        #expect(throws: DocumentError.folderMissing) { try DiskFileIO.writeDocument("x", encoding: .utf8, to: url) }
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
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

@Test func restoredDirtyTabGetsDiskBaseline() {
    let tab = PersistedTab(content: "draft", filePath: "/tmp/x.txt", dirty: true).toTabRecord()
    #expect(tab.dirty)
    #expect(tab.diskSnapshot == nil)
    var record = tab
    record.updateDiskBaseline(from: loadedDocument("draft"))
    #expect(!record.dirty)
    #expect(record.content == "draft")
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

@Test func closedTabHistoryIsBoundedAndReopens() throws {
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

@Test func closingTabsKeepsASensibleActiveTab() {
    let tabs = (0..<5).map { TabRecord(content: "\($0)") }
    let manager = TabManager(tabs: tabs, activeIndex: 3)
    let removed = manager.closeTabs(ids: [tabs[1].id, tabs[3].id])
    #expect(removed.map(\.content) == ["1", "3"])
    #expect(manager.tabs.map(\.content) == ["0", "2", "4"])
    #expect(manager.activeTab.content == "4", "the next surviving tab becomes active")

    manager.closeTabs(ids: Set(manager.tabs.map(\.id)))
    #expect(manager.tabs.count == 1)
    #expect(manager.activeTab.isUntouchedUntitled)
}

@Test func movingTabsKeepsTheActiveTab() {
    let tabs = (0..<4).map { TabRecord(content: "\($0)") }
    let manager = TabManager(tabs: tabs, activeIndex: 1)
    #expect(manager.moveTab(id: tabs[0].id, to: 3))
    #expect(manager.tabs.map(\.content) == ["1", "2", "3", "0"])
    #expect(manager.activeTab.content == "1")
    #expect(manager.moveTab(id: tabs[1].id, to: 99))
    #expect(manager.tabs.map(\.content) == ["2", "3", "0", "1"])
    #expect(manager.activeIndex == 3)
    #expect(!manager.moveTab(id: tabs[1].id, to: 3))
}

@Test func tabManagerLifecycleOpenClose() {
    let mgr = TabManager()
    #expect(mgr.tabs.count == 1)
    #expect(mgr.activeTab.title == "Untitled")
    #expect(mgr.activeTab.isUntouchedUntitled)

    let fileA = URL(fileURLWithPath: "/tmp/letters_alpha.txt")
    let initialID = mgr.activeTabID
    #expect(mgr.openLoadedFile(url: fileA, document: loadedDocument("Alpha text")) == .reused(id: initialID))
    #expect(mgr.tabs.count == 1)
    #expect(mgr.activeTab.title == "letters_alpha.txt")

    #expect(mgr.openLoadedFile(url: fileA, document: loadedDocument("Alpha text")) == .alreadyOpen(index: 0))
    #expect(mgr.tabs.count == 1)

    let tab2 = mgr.addNewTab()
    #expect(mgr.tabs.count == 2)
    #expect(mgr.activeIndex == 1)
    let tab3 = mgr.addNewTab()
    #expect(mgr.tabs.count == 3)
    #expect(mgr.activeIndex == 2)

    #expect(mgr.selectTabShortcut(number: 1))
    #expect(mgr.activeIndex == 0)
    #expect(mgr.selectTabShortcut(number: 9))
    #expect(mgr.activeIndex == 2, "Cmd+9 jumps to the last tab")
    mgr.selectNextTab()
    #expect(mgr.activeIndex == 0, "Ctrl+Tab wraps from last to first")
    mgr.selectPreviousTab()
    #expect(mgr.activeIndex == 2, "Ctrl+Shift+Tab wraps from first to last")

    let removed = mgr.closeTabs(ids: Set(mgr.tabs.map(\.id)).subtracting([tab2.id]))
    #expect(removed.count == 2)
    #expect(mgr.tabs.count == 1)
    #expect(mgr.activeTabID == tab2.id)

    #expect(mgr.closeTabs(ids: [tab2.id]).map(\.id) == [tab2.id])
    #expect(mgr.tabs.count == 1)
    #expect(mgr.activeTab.title == "Untitled")
    #expect(mgr.activeTab.content == "")
    #expect(mgr.activeTabID != tab2.id && mgr.activeTabID != tab3.id)
}

@Test func unsavedTabsAreTitledByTheirFirstLine() {
    func title(_ content: String) -> String { TabRecord(content: content).title }
    #expect(title("Groceries\n\nmilk") == "Groceries")
    #expect(title("\n  \r\n\tMy\tday \r\nrest") == "My day", "leading blank lines are skipped")
    #expect(title(" \n\t ") == "Untitled")
    #expect(title("👋🏽 Hi") == "👋🏽 Hi")
    #expect(title(String(repeating: "a", count: 500)).count == LettersDefaults.maxTitleLength)
    let cut = title(String(repeating: "a", count: LettersDefaults.maxTitleLength - 1) + "👋🏽b")
    #expect(cut.hasSuffix("a👋🏽"), "an emoji at the limit is not split")
}

@Test func savingAnUnsavedTabTurnsItIntoTheFile() {
    let manager = TabManager()
    let id = manager.activeTabID
    manager.updateContent(id: id, content: "First line\nbody")
    #expect(manager.activeTab.title == "First line")

    manager.markTabSaved(id: id, url: URL(fileURLWithPath: "/tmp/journal.txt"), version: nil, encoding: .utf8)
    #expect(manager.activeTabID == id)
    #expect(manager.activeTab.title == "journal.txt")
    manager.updateContent(id: id, content: "Changed line\nbody")
    #expect(manager.activeTab.title == "journal.txt", "a file keeps its name while its text changes")
    #expect(manager.activeTab.dirty)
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

@Test func folderTreeKeepsItsNodesOnRefresh() throws {
    try withTempDir { dir in
        let sub = dir.appending(path: "sub", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        for name in ["file10.txt", "file2.txt", ".hidden", "sub/inner.txt"] {
            try Data().write(to: dir.appending(path: name))
        }
        let root = FileNode(url: dir)
        #expect(root.children.map(\.name) == ["sub", "file2.txt", "file10.txt"])
        let folder = root.children[0]
        #expect(folder.children.map(\.name) == ["inner.txt"])
        #expect(root.refresh().isEmpty)

        try Data().write(to: dir.appending(path: "sub/new.txt"))
        try FileManager.default.removeItem(at: dir.appending(path: "file2.txt"))
        #expect(root.refresh().map(\.name) == [dir.lastPathComponent, "sub"])
        #expect(root.children[0] === folder)
        #expect(root.loadedNode(for: dir.appending(path: "sub/new.txt"))?.name == "new.txt")
    }
}

// MARK: - Markdown

@Test func markdownFillsTheGapsOfTheSystemParser() throws {
    let blocks = MarkdownDocument.parse("""
    ---
    title: Plan
    ---
    # Heading

    - [x] done
    - [ ] open
    - plain

    | A | B |
    |---|--:|
    |   | 1 |
    """)
    #expect(blocks[0].kind == .metadata)
    #expect(blocks[0].spans.map(\.text) == ["title: Plan"])
    #expect(blocks[1].kind == .heading(level: 1))
    #expect(blocks[1].line == 4, "lines count from the top of the file")

    let markers = blocks[2...4].map { block -> MarkdownBlock.Marker? in
        if case .item(_, _, let marker)? = block.containers.last { marker } else { nil }
    }
    #expect(markers == [.task(done: true), .task(done: false), .bullet])
    #expect(blocks[2...4].map { $0.spans.map(\.text).joined() } == ["done", "open", "plain"])

    guard case .table(let table) = try #require(blocks.last).kind else { Issue.record("no table"); return }
    #expect(table.alignments == [.left, .right])
    #expect(table.rows.map { $0.map { $0.map(\.text).joined() } } == [["A", "B"], ["", "1"]])
}

/// AppKit crashes when it draws an image whose size isn't finite.
@Test func imageSizesAreLimited() {
    let huge = String(repeating: "9", count: 400)
    let spans = MarkdownDocument.parse("<img src=\"a.png\" width=\"\(huge)\" height=\"\(huge)%\">")[0].spans
    #expect(spans.map(\.imageWidth) == [.points(10_000)] && spans.map(\.imageHeight) == [.fraction(1)])
}

@Test func markdownReadsTheHTMLOfReadmes() throws {
    let blocks = MarkdownDocument.parse("""
    <p align="center">
      <img src="icon.png" width="128" alt="Icon">
    </p>

    <h1 align="center">Fish &amp; Co</h1>

    <div align="center">

    A **tiny** app.<br>Press <kbd>K</kbd>.

    </div>

    Left <!-- hidden -->again.

    <table>
      <tr><td>a</td><td><b>1</b></td></tr>
      <tr><td>b</td></tr>
    </table>
    """)
    #expect(blocks.map(\.alignment) == [.center, .center, .center, .left, .left])
    #expect(blocks[0].spans == [MarkdownSpan(text: "Icon", image: URL(string: "icon.png"), imageWidth: .points(128))])
    #expect(blocks[1].kind == .heading(level: 1))
    #expect(blocks[1].line == 5)
    #expect(blocks.map { $0.spans.map(\.text).joined() }[1...3] == ["Fish & Co", "A tiny app.\u{2028}Press K.", "Left again."])
    #expect(blocks[2].spans.filter { $0.style == .code }.map(\.text) == ["K"])

    guard case .table(let table) = try #require(blocks.last).kind else { Issue.record("no table"); return }
    #expect(table.rows.map { $0.map { $0.map(\.text).joined() } } == [["", ""], ["a", "1"], ["b", ""]], "the header is empty")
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
}

@Test func displayMathSplitsItsParagraphAndKeepsLines() {
    let blocks = MarkdownDocument.parse("Before\n$$\nx\n\\\\ y\n$$\nafter $a\n= b$ it.\n\n# End")
    #expect(blocks.map(\.kind) == [.paragraph, .math, .paragraph, .heading(level: 1)])
    #expect(blocks.map(\.line) == [1, 2, 6, 9])
    #expect(blocks[1].spans.first?.text == "$$\nx\n\\\\ y\n$$")
    #expect(blocks[1].spans.first?.math?.latex == "x\n\\\\ y")
    #expect(blocks[2].spans.compactMap(\.math?.latex) == ["a\n= b"])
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
    }
}

@Test func textChangesMapPlaces() {
    let change = TextChange(from: "one two three", to: "one 2, 2 three")
    #expect(change.old == NSRange(location: 4, length: 3) && change.new == NSRange(location: 4, length: 4))
    #expect(change.map(2) == 2 && change.map(4) == 4 && change.map(6) == 6 && change.map(8) == 9)
    #expect(change.map(NSRange(location: 8, length: 5)) == NSRange(location: 9, length: 5))
    #expect(TextChange(from: "aa", to: "aaa").new.length == 1)
    #expect(TextChange(from: "abc", to: "").map(NSRange(location: 1, length: 2)) == NSRange(location: 0, length: 0))
    // Several places at once.
    let (old, new) = ("a\nb\nc\nd\ne", "new\na\nb\nd2\nx\ne2")
    let several = TextChange(from: old, to: new)
    #expect(several.map((old as NSString).range(of: "b")) == (new as NSString).range(of: "b"))
    #expect(several.map(9) <= (new as NSString).length)
    // 👋 and 👍 share their first half.
    #expect(TextChange(from: "👋", to: "👍").old == NSRange(location: 0, length: 2))
}

@Test func previewsReadMoreThanLettersCanSave() throws {
    try withTempDir { dir in
        let file = dir.appending(path: "a.txt")
        try Data("one\ntwo\nthree".utf8).write(to: file)
        #expect(try DiskFileIO.readPreview(at: file, maxBytes: 100) == "one\ntwo\nthree")
        #expect(try DiskFileIO.readPreview(at: file, maxBytes: 9) == "one\ntwo\n", "cut at a line break")
        try Data(String(repeating: "é", count: 10).utf8).write(to: file)
        #expect(try DiskFileIO.readPreview(at: file, maxBytes: 9) == "éééé", "never within a character")
        try Data([0x63, 0x61, 0x66, 0xE9]).write(to: file)
        #expect(try DiskFileIO.readPreview(at: file, maxBytes: 100) == "café")
        try Data([0x63, 0, 0xE9]).write(to: file)
        #expect(throws: DocumentError.self) { try DiskFileIO.readPreview(at: file, maxBytes: 100) }

        let session = dir.appending(path: "session.json")
        #expect(SessionStore.settings(at: session) == Settings())
        try SessionStore.save(SessionData(settings: Settings(fontSize: 20)), to: session)
        #expect(SessionStore.settings(at: session).fontSize == 20)
    }
}
