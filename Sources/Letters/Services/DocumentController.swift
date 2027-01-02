import Cocoa
import LettersCore

@MainActor
protocol DocumentControllerDelegate: AnyObject {
    var window: NSWindow? { get }
    /// Called after tabs changed. `replaced`: tabs whose text changed outside their editor; `removed`: closed tabs
    /// and tabs that now hold another file.
    func documentsDidChange(replaced: Set<UUID>, removed: Set<UUID>)
    /// Called when a file was opened to stay, not as a preview, or saved in a new place.
    func documentWasOpened(_ url: URL)
    /// Only the tab's saved state changed.
    func documentWasAutosaved(_ id: UUID)
}

/// Opening, saving, reloading and closing documents: file identity, external-change detection and close confirmation.
/// Disk I/O runs off the main actor; completions re-check that their tab still exists.
@MainActor
final class DocumentController {
    let tabs: TabManager
    private(set) var closedTabs: ClosedTabHistory
    weak var delegate: DocumentControllerDelegate?
    private var savingTabIDs: Set<UUID> = []
    private var isWatching = false
    private var watcher: FileWatcher?
    /// Finds files that another app moves.
    private var bookmarks: [UUID: Data] = [:]
    /// Tabs with unsaved edits whose file was changed by another app, until the user was asked.
    private var conflicts: Set<UUID> = []
    /// Tabs whose conflict is being asked about, until the answer is applied. The question closes before that.
    private var askingTabIDs: Set<UUID> = []
    /// Saves the files of edited tabs by itself. Notes, missing files and files that another app changed wait for the user.
    var autosaves = false {
        didSet { if autosaves != oldValue { scheduleAutosave() } }
    }
    private var pendingAutosave: Task<Void, Never>?
    private var runningAutosaves: [UUID: Task<Void, Never>] = [:]
    /// Tabs whose failed autosave was reported, until a save succeeds.
    private var reportedFailures: Set<UUID> = []
    private var lastActiveTabID: UUID?
    /// Counts previews, so a slow read can't replace a file clicked later.
    private var previewRequest = 0

    init(tabs: TabManager, closedTabs: ClosedTabHistory) {
        self.tabs = tabs
        self.closedTabs = closedTabs
    }

    private func notify(replaced: Set<UUID> = [], removed: Set<UUID> = []) {
        delegate?.documentsDidChange(replaced: replaced, removed: removed)
    }

    /// Takes over the notes of a window that closes, including its closed ones. If `save` fails, they are taken out
    /// again: their window stays open, and its notes may change before it closes.
    func addNotes(_ notes: [TabRecord], closed: ClosedTabHistory, save: () throws -> Void) rethrows {
        let known = Set(tabs.tabs.map(\.id))
        let ownClosedTabs = closedTabs
        tabs.append(notes)
        closedTabs.addDrafts(from: closed)
        notify()
        do { try save() } catch {
            closedTabs = ownClosedTabs
            let removed = tabs.closeTabs(ids: Set(notes.map(\.id)).subtracting(known))
            notify(removed: Set(removed.map(\.id)))
            throw error
        }
    }

    // MARK: - Open

    /// Lets the user choose files and folders.
    func runOpenPanel(foldersOnly: Bool = false) async -> [URL] {
        guard let window = delegate?.window else { return [] }
        let panel = NSOpenPanel()
        panel.canChooseFiles = !foldersOnly
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : []
    }

    func open(_ urls: [URL], preview: Bool = false) async {
        previewRequest += 1
        let request = previewRequest
        for url in urls {
            let document: LoadedDocument
            do {
                document = try await Self.read(url)
                guard !preview || request == previewRequest else { return }
            } catch {
                guard !preview || request == previewRequest else { return }
                await presentError(error, title: "Couldn’t open “\(url.lastPathComponent)”")
                continue
            }
            if !preview { delegate?.documentWasOpened(url) }
            switch tabs.openLoadedFile(url: url, document: document, preview: preview) {
            case .alreadyOpen(let index):
                notify()
                await refresh(tabs.tabs[index].id)
            case .reused(let id):
                forgetFile(of: id)
                notify(removed: [id])
            case .appended:
                notify()
            }
        }
    }

    static var documentationURL: URL? { Bundle.main.url(forResource: "Documentation", withExtension: "md") }

    /// Opens the documentation inside the app, right away so that a first launch doesn't show an empty tab before.
    func openDocumentation(at url: URL? = documentationURL) {
        guard let url, let document = try? DiskFileIO.readDocument(at: url) else { return }
        if case .reused(let id) = tabs.openLoadedFile(url: url, document: document, isReadOnly: true) {
            forgetFile(of: id)
            notify(removed: [id])
        } else {
            notify()
        }
    }

    /// Makes the tab match the file, leaving the editor (caret, undo) alone when only the version changed.
    private func apply(_ document: LoadedDocument, to id: UUID) {
        if let tab = tabs.tab(id: id), !tab.isImage, !document.isImage, tab.content.utf8.elementsEqual(document.text.utf8) {
            tabs.updateDiskBaseline(id: id, from: document)
            notify()
        } else {
            tabs.reloadTab(id: id, from: document)
            notify(replaced: [id])
        }
    }

    // MARK: - Changes by other apps

    /// Starts to follow the files of all tabs, and picks up what changed before.
    func startWatching(documentation: URL? = documentationURL) {
        isWatching = true
        // The app may be somewhere else since the last launch.
        if let documentation {
            for tab in tabs.tabs where tab.isReadOnly { tabs.relink(id: tab.id, to: documentation) }
        }
        tabsDidChange()
    }

    /// Follows the files of the current tabs and asks about the active one, if necessary.
    func tabsDidChange() {
        guard isWatching else { return }
        if tabs.activeTabID != lastActiveTabID {
            lastActiveTabID = tabs.activeTabID
            Task { await autosaveAll() }
        } else {
            scheduleAutosave()
        }
        let paths = Set(tabs.tabs.compactMap { $0.fileURL.map(FileIdentity.key(for:)) })
        if paths != watcher?.paths ?? [] {
            watcher = FileWatcher(paths: paths) { [weak self] in self?.refreshAll() }
            // The new watcher doesn't report what happened before it.
            refreshAll()
        }
        let ids = Set(tabs.tabs.map(\.id))
        conflicts.formIntersection(ids)
        reportedFailures.formIntersection(ids)
        bookmarks = bookmarks.filter { ids.contains($0.key) }
        askAboutActiveConflict()
    }

    /// The tab holds another file now, so it must not follow the old one.
    private func forgetFile(of id: UUID) {
        bookmarks[id] = nil
        conflicts.remove(id)
        reportedFailures.remove(id)
    }

    private func refreshAll() {
        for tab in tabs.tabs where tab.filePath != nil {
            Task { await refresh(tab.id) }
        }
    }

    /// Picks up what happened to the tab's file. Unsaved edits are kept until the user decides.
    private func refresh(_ id: UUID) async {
        // Saving detects changes itself, and its own is reported once it is done.
        guard let old = tabs.tab(id: id), let url = old.fileURL, !isSaving(id) else { return }
        // Without a snapshot the file has to be read again, even if it is the known version.
        let version = old.diskSnapshot == nil ? nil : old.diskVersion
        let bookmark = bookmarks[id]
        let result = await Task.detached(priority: .userInitiated) {
            await DiskFileIO.checkFile(at: url, version: version, bookmark: bookmark)
        }.value
        guard let tab = tabs.tab(id: id), tab.fileURL == url, !isSaving(id) else { return }
        guard tab.diskVersion == old.diskVersion, (tab.diskSnapshot == nil) == (old.diskSnapshot == nil) else { return await refresh(id) }
        bookmarks[id] = result.bookmark

        switch result.state {
        case .unchanged:
            conflicts.remove(id)
        case .changed(let document):
            if !tab.dirty || tab.isMissingUnedited || (!tab.isImage && !document.isImage && tab.content.utf8.elementsEqual(document.text.utf8)) {
                conflicts.remove(id)
                apply(document, to: id)
            } else if tab.diskVersion == document.version {
                // A restored draft, or a file that is back.
                conflicts.remove(id)
                tabs.updateDiskBaseline(id: id, from: document)
                notify()
            } else {
                conflicts.insert(id)
                askAboutActiveConflict()
            }
        case .moved(let new) where tabs.indexOfTab(linkedTo: new, excluding: id) == nil:
            tabs.relink(id: id, to: new)
            notify()
        case .moved, .gone:
            conflicts.remove(id)
            guard tab.diskSnapshot != nil else { return }
            tabs.markDiskFileMissing(id: id)
            notify()
        case .unknown:
            break
        }
    }

    /// Asks which version to keep once the tab is on screen and nothing else is being asked.
    func askAboutActiveConflict() {
        guard conflicts.contains(tabs.activeTabID) else { return }
        Task { await askAboutConflict(tabs.activeTabID) }
    }

    private func askAboutConflict(_ id: UUID) async {
        func canAsk() -> Bool {
            guard let window = delegate?.window, window.isVisible, window.attachedSheet == nil else { return false }
            return conflicts.contains(id) && tabs.activeTabID == id && !isSaving(id) && !askingTabIDs.contains(id)
        }
        guard canAsk(), let url = tabs.tab(id: id)?.fileURL, let document = try? await Self.read(url), canAsk(),
              let tab = tabs.tab(id: id), tab.fileURL == url
        else { return }
        conflicts.remove(id)
        guard document.version != tab.diskVersion else { return }
        askingTabIDs.insert(id)
        defer { askingTabIDs.remove(id) }

        let alert = NSAlert(
            "“\(tab.title)” was changed by another app",
            "You have unsaved edits. If you keep them, saving replaces the other version. If you reload, your edits are lost.",
            buttons: ["Keep Edits", "Reload"]
        )
        alert.buttons[1].hasDestructiveAction = true
        let reloads = await alert.present(for: delegate?.window) == .alertSecondButtonReturn
        // It may have changed again in the meantime.
        let latest = (try? await Self.read(url)) ?? document
        guard tabs.tab(id: id)?.fileURL == url else { return }
        conflicts.remove(id)
        if reloads {
            apply(latest, to: id)
        } else {
            tabs.updateDiskBaseline(id: id, from: latest)
            notify()
        }
        await refresh(id)
    }

    // MARK: - Save

    /// Saves to the linked file (Save As for scratchpads). Returns false if cancelled or failed.
    @discardableResult
    func save(_ id: UUID) async -> Bool {
        await waitForAutosaves(of: [id])
        guard let tab = tabs.tab(id: id), tab.canSave else { return false }
        guard let url = tab.fileURL else { return await saveAs(id) }
        guard savingTabIDs.insert(id).inserted else { return false }
        defer { savingTabIDs.remove(id) }

        var mode = WriteMode.ifUnchangedOrMissing
        while let tab = tabs.tab(id: id) {
            if let saved = await write(tab, to: url, mode) {
                if !saved { refreshAfterSaving(id) }
                return saved
            }
            // It is asked about now, so not again afterwards.
            conflicts.remove(id)
            switch await askAboutConflict(title: tab.title) {
            case .alertFirstButtonReturn:
                savingTabIDs.remove(id)
                return await saveAs(id)
            case .alertSecondButtonReturn:
                await reloadFromDisk(id)
                return false
            case .alertThirdButtonReturn:
                mode = .always
            default:
                if tabs.tab(id: id)?.dirty == false { refreshAfterSaving(id) }
                return false
            }
        }
        return false
    }

    /// Picks up what happened to the file during a save that failed or was cancelled. Runs once the save is over.
    private func refreshAfterSaving(_ id: UUID) {
        Task { await refresh(id) }
    }

    @discardableResult
    func saveAs(_ id: UUID) async -> Bool {
        guard let window = delegate?.window, let tab = tabs.tab(id: id), tab.canSave else { return false }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowsOtherFileTypes = true
        panel.nameFieldStringValue = tab.suggestedSaveFilename
        panel.directoryURL = tab.fileURL?.deletingLastPathComponent()
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return false }

        var otherID: UUID?
        if let index = tabs.indexOfTab(linkedTo: url, excluding: id) {
            let other = tabs.tabs[index]
            otherID = other.id
            let alert = NSAlert(
                "“\(url.lastPathComponent)” is open in another tab",
                other.dirty ? "Replacing it closes that tab, and its unsaved changes will be lost." : "Replacing it closes that tab.",
                buttons: ["Replace", "Cancel"]
            )
            alert.buttons[0].hasDestructiveAction = true
            guard await alert.present(for: window) == .alertFirstButtonReturn else { return false }
        }
        return await save(id, as: url, replacing: otherID)
    }

    /// Saves to another file. The tab `otherID`, which holds that file, closes without saving, but only once the file is written.
    func save(_ id: UUID, as url: URL, replacing otherID: UUID?) async -> Bool {
        let saving = Set([id, otherID].compactMap(\.self))
        await waitForAutosaves(of: saving)
        guard let tab = tabs.tab(id: id), savingTabIDs.isDisjoint(with: saving) else { return false }
        savingTabIDs.formUnion(saving)
        defer { savingTabIDs.subtract(saving) }
        guard await write(tab, to: url, .always) == true else { return false }
        if let otherID {
            tabs.closeTabs(ids: [otherID])
            notify(removed: [otherID])
        }
        delegate?.documentWasOpened(url)
        return true
    }

    /// When to write a file, compared with the version the tab knows. Anything else is a conflict.
    enum WriteMode {
        case ifUnchanged, ifUnchangedOrMissing, always
    }

    /// Writes the tab's current text and records the save. Returns nil on a conflict, false if the write failed.
    private func write(_ tab: TabRecord, to url: URL, _ mode: WriteMode) async -> Bool? {
        do {
            guard try await store(tab, to: url, mode) else { return nil }
            notify()
            return true
        } catch {
            await presentSaveError(error, url: url)
            return false
        }
    }

    /// Returns false on a conflict.
    private func store(_ tab: TabRecord, to url: URL, _ mode: WriteMode) async throws -> Bool {
        guard let version = try await Self.write(tab.content, encoding: tab.encoding, to: url, expecting: tab.diskVersion, mode) else { return false }
        // The text is saved, but the tab may have been taken over by another file meanwhile.
        if let current = tabs.tab(id: tab.id), current.fileURL != tab.fileURL { return true }
        if tab.fileURL != url { forgetFile(of: tab.id) }
        conflicts.remove(tab.id)
        reportedFailures.remove(tab.id)
        tabs.markTabSaved(id: tab.id, url: url, version: version, encoding: tab.encoding, content: tab.content)
        return true
    }

    private func presentSaveError(_ error: any Error, url: URL) async {
        await presentError(error, title: "Couldn’t save “\(url.lastPathComponent)”")
    }

    func isSaving(_ id: UUID) -> Bool {
        savingTabIDs.contains(id)
    }

    private func askAboutConflict(title: String) async -> NSApplication.ModalResponse {
        let alert = NSAlert(
            "“\(title)” changed on disk", "It was changed by another app since you opened it.",
            buttons: ["Save As…", "Reload", "Overwrite", "Cancel"]
        )
        alert.buttons[2].hasDestructiveAction = true
        return await alert.present(for: delegate?.window)
    }

    private func reloadFromDisk(_ id: UUID) async {
        guard let url = tabs.tab(id: id)?.fileURL else { return }
        do {
            let document = try await Self.read(url)
            guard tabs.tab(id: id)?.fileURL == url else { return }
            apply(document, to: id)
        } catch {
            await presentError(error, title: "Couldn’t reload “\(url.lastPathComponent)”")
        }
    }

    // MARK: - Autosave

    /// Saves after a short pause in typing.
    func scheduleAutosave() {
        pendingAutosave?.cancel()
        guard tabs.tabs.contains(where: canAutosave) else { return }
        pendingAutosave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(LettersDefaults.fileAutosaveDelaySeconds))
            guard !Task.isCancelled else { return }
            await self?.autosaveAll()
        }
    }

    var hasChangesToAutosave: Bool { !runningAutosaves.isEmpty || tabs.tabs.contains(where: canAutosave) }

    func autosaveAll(reportsFailures: Bool = true) async {
        for id in tabs.tabs.map(\.id) { await autosave(id, reportsFailure: reportsFailures) }
    }

    /// Without a snapshot or a version, the file is missing or wasn't read yet.
    private func canAutosave(_ tab: TabRecord) -> Bool {
        autosaves && tab.dirty && tab.diskSnapshot != nil && tab.diskVersion != nil && !conflicts.contains(tab.id) && !askingTabIDs.contains(tab.id)
    }

    /// Returns once none of the tabs is being autosaved. Another autosave may start while this waits for the first.
    private func waitForAutosaves(of ids: Set<UUID>) async {
        while let running = ids.lazy.compactMap({ self.runningAutosaves[$0] }).first { await running.value }
    }

    /// Returns once the tab's current text is saved, or can't be.
    private func autosave(_ id: UUID, reportsFailure: Bool) async {
        await waitForAutosaves(of: [id])
        guard let tab = tabs.tab(id: id), canAutosave(tab), let url = tab.fileURL, savingTabIDs.insert(id).inserted else { return }
        let task = Task {
            var isConflict = false
            do {
                isConflict = try await !store(tab, to: url, .ifUnchanged)
                if !isConflict { delegate?.documentWasAutosaved(id) }
            } catch where reportsFailure && reportedFailures.insert(id).inserted {
                Task { await presentSaveError(error, url: url) }
            } catch {}
            savingTabIDs.remove(id)
            runningAutosaves[id] = nil
            // Another app changed, moved or deleted the file.
            if isConflict { await refresh(id) }
        }
        runningAutosaves[id] = task
        await task.value
    }

    // MARK: - Renamed and trashed files

    func isSaving(in item: URL) -> Bool {
        tabs.tabs(in: item).contains { isSaving($0.id) }
    }

    func itemWasRenamed(_ item: URL, to name: String) {
        closedTabs.followRename(of: item, to: name)
        if tabs.followRename(of: item, to: name) { notify() }
    }

    /// Closes the tabs of files that are now in the Trash. Unsaved edits stay open: their tab is the only copy.
    func itemsWereTrashed(_ items: [URL]) {
        let affected = items.flatMap(tabs.tabs(in:))
        guard !affected.isEmpty else { return }
        for tab in affected where tab.dirty { tabs.markDiskFileMissing(id: tab.id) }
        let removed = tabs.closeTabs(ids: Set(affected.filter { !$0.dirty }.map(\.id)))
        notify(removed: Set(removed.map(\.id)))
    }

    // MARK: - Close

    /// Closes tabs per the close policy: unsaved files are autosaved or ask to save first, scratchpads with text go to the
    /// recently closed history. Cancelling or a failed save keeps every tab open.
    @discardableResult
    func close(_ ids: [UUID]) async -> Bool {
        var discarded: Set<UUID> = []
        for id in ids {
            await autosave(id, reportsFailure: false)
            guard let tab = tabs.tab(id: id), tab.dirty else { continue }
            if tabs.selectTab(id: id) { notify() }
            switch await askToSave(title: tab.title) {
            case .alertFirstButtonReturn:
                guard await save(id) else { return false }
            case .alertThirdButtonReturn:
                discarded.insert(id)
            default:
                return false
            }
        }
        // Edits made while a save or prompt was pending must not be dropped.
        guard !ids.contains(where: { !discarded.contains($0) && tabs.tab(id: $0)?.dirty == true }) else { return false }

        let closing = Set(ids)
        for (index, tab) in tabs.tabs.enumerated() where closing.contains(tab.id) {
            closedTabs.push(tab, index: index)
        }
        let removed = tabs.closeTabs(ids: closing)
        notify(removed: Set(removed.map(\.id)))
        return true
    }

    private func askToSave(title: String) async -> NSApplication.ModalResponse {
        let alert = NSAlert(
            "Save changes to “\(title)”?", "Your changes will be lost if you don’t save them.", buttons: ["Save", "Cancel", "Don’t Save"]
        )
        alert.buttons[2].hasDestructiveAction = true
        return await alert.present(for: delegate?.window)
    }

    func reopenClosedTab() async {
        guard let entry = closedTabs.popLast() else { return }
        guard let path = entry.tab.filePath else {
            var persisted = entry.tab
            if tabs.index(of: persisted.id) != nil { persisted.id = UUID() }
            return insert(persisted.toTabRecord(), at: entry.index)
        }
        let url = URL(fileURLWithPath: path)
        if let index = tabs.indexOfTab(linkedTo: url) {
            tabs.selectTab(at: index)
            return notify()
        }
        do {
            let document = try await Self.read(url)
            if let index = tabs.indexOfTab(linkedTo: url) {
                tabs.selectTab(at: index)
            } else {
                return insert(TabRecord(url: url, document: document), at: entry.index)
            }
            notify()
        } catch {
            await presentError(error, title: "Couldn’t reopen “\(url.lastPathComponent)”")
        }
    }

    private func insert(_ tab: TabRecord, at index: Int) {
        let old = Set(tabs.tabs.map(\.id))
        tabs.insert(tab, at: index)
        notify(removed: old.subtracting(tabs.tabs.map(\.id)))
    }

    // MARK: - Helpers

    func presentError(_ error: any Error, title: String) async {
        _ = await NSAlert(title, error.localizedDescription).present(for: delegate?.window)
    }

    private static func read(_ url: URL) async throws -> LoadedDocument {
        try await Task.detached(priority: .userInitiated) { try DiskFileIO.readDocument(at: url) }.value
    }

    /// Returns nil on a conflict.
    static func write(
        _ text: String,
        encoding: TextEncoding,
        to url: URL,
        expecting expected: FileVersion?,
        _ mode: WriteMode
    ) async throws -> FileVersion? {
        try await Task.detached(priority: .userInitiated) {
            if mode != .always {
                let current = DiskFileIO.currentVersion(of: url)
                guard current == expected || (current == nil && mode == .ifUnchangedOrMissing) else { return nil }
            }
            return try DiskFileIO.writeDocument(text, encoding: encoding, to: url)
        }.value
    }
}
