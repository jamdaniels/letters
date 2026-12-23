import Cocoa
import LettersCore

@MainActor
protocol DocumentControllerDelegate: AnyObject {
    var window: NSWindow? { get }
    /// Called after tabs changed. `replaced`: tabs whose text changed outside their editor; `removed`: closed tabs
    /// and tabs that now hold another file.
    func documentsDidChange(replaced: Set<UUID>, removed: Set<UUID>)
}

/// Opening, saving, reloading and closing documents: file identity, external-change detection and close confirmation.
/// Disk I/O runs off the main actor; completions re-check that their tab still exists.
@MainActor
final class DocumentController {
    let tabs: TabManager
    private(set) var closedTabs: ClosedTabHistory
    weak var delegate: DocumentControllerDelegate?
    private var savingTabIDs: Set<UUID> = []
    /// Counts previews, so a slow read can't replace a file clicked later.
    private var previewRequest = 0

    init(tabs: TabManager, closedTabs: ClosedTabHistory) {
        self.tabs = tabs
        self.closedTabs = closedTabs
    }

    private func notify(replaced: Set<UUID> = [], removed: Set<UUID> = []) {
        delegate?.documentsDidChange(replaced: replaced, removed: removed)
    }

    /// Takes over the notes of a window that closes, including its closed ones.
    func addNotes(_ notes: [TabRecord], closed: ClosedTabHistory) {
        tabs.append(notes)
        closedTabs.addDrafts(from: closed)
        notify()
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
            switch tabs.openLoadedFile(url: url, document: document, preview: preview) {
            case .alreadyOpen(let index):
                notify()
                await reconcile(tabs.tabs[index].id, with: document)
            case .reused(let id):
                notify(removed: [id])
            case .appended:
                notify()
            }
        }
    }

    /// A file that is already open was opened again: pick up disk changes without silently discarding edits.
    private func reconcile(_ id: UUID, with document: LoadedDocument) async {
        guard let tab = tabs.tab(id: id), document.version != tab.diskVersion else { return }
        if tab.dirty {
            let alert = NSAlert()
            alert.messageText = "“\(tab.title)” changed on disk"
            alert.informativeText = "Keep your edits or reload the file?"
            alert.addButton(withTitle: "Keep Edits")
            alert.addButton(withTitle: "Reload").hasDestructiveAction = true
            guard await alert.present(for: delegate?.window) == .alertSecondButtonReturn, tabs.tab(id: id) != nil else { return }
        }
        apply(document, to: id)
    }

    /// Makes the tab match the file, leaving the editor (caret, undo) alone when only the version changed.
    private func apply(_ document: LoadedDocument, to id: UUID) {
        if tabs.tab(id: id)?.content.utf8.elementsEqual(document.text.utf8) == true {
            tabs.updateDiskBaseline(id: id, from: document)
            notify()
        } else {
            tabs.reloadTab(id: id, from: document)
            notify(replaced: [id])
        }
    }

    /// After restoring a session: reload clean tabs whose file changed, record the disk state of unsaved tabs and
    /// keep the session copy of files that are gone.
    func refreshRestoredTabs() async {
        let restored = tabs.tabs.compactMap { tab in tab.fileURL.map { (tab.id, $0, tab.diskVersion, tab.dirty) } }
        for (id, url, version, wasDirty) in restored {
            let result = await Task.detached(priority: .utility) { () -> Result<LoadedDocument, any Error>? in
                // A clean tab whose file is unchanged needs no read.
                if !wasDirty, version != nil, DiskFileIO.currentVersion(of: url) == version { return nil }
                return Result { try DiskFileIO.readDocument(at: url) }
            }.value
            guard let result, let tab = tabs.tab(id: id), tab.diskVersion == version else { continue }
            switch result {
            case .success(let document) where wasDirty:
                // A file changed since the draft was made keeps its old version, so Save reports the conflict.
                guard version == nil || document.version == version else { continue }
                tabs.updateDiskBaseline(id: id, from: document)
                notify()
            case .success(let document):
                guard !tab.dirty, document.version != version else { continue }
                apply(document, to: id)
            case .failure(let error):
                guard (error as? CocoaError)?.code == .fileReadNoSuchFile else { continue }
                tabs.markDiskFileMissing(id: id)
                notify()
            }
        }
    }

    // MARK: - Save

    /// Saves to the linked file (Save As for scratchpads). Returns false if cancelled or failed.
    @discardableResult
    func save(_ id: UUID) async -> Bool {
        guard let tab = tabs.tab(id: id), !tab.isImage else { return false }
        guard let url = tab.fileURL else { return await saveAs(id) }
        guard savingTabIDs.insert(id).inserted else { return false }
        defer { savingTabIDs.remove(id) }

        var overwrite = false
        while let tab = tabs.tab(id: id) {
            if let saved = await write(tab, to: url, expecting: tab.diskVersion, overwrite: overwrite) {
                return saved
            }
            switch await askAboutConflict(title: tab.title) {
            case .alertFirstButtonReturn:
                savingTabIDs.remove(id)
                return await saveAs(id)
            case .alertSecondButtonReturn:
                await reloadFromDisk(id)
                return false
            case .alertThirdButtonReturn:
                overwrite = true
            default:
                return false
            }
        }
        return false
    }

    @discardableResult
    func saveAs(_ id: UUID) async -> Bool {
        guard let window = delegate?.window, let tab = tabs.tab(id: id), !tab.isImage else { return false }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowsOtherFileTypes = true
        panel.nameFieldStringValue = tab.suggestedSaveFilename
        panel.directoryURL = tab.fileURL?.deletingLastPathComponent()
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return false }

        if let index = tabs.indexOfTab(linkedTo: url, excluding: id) {
            let otherID = tabs.tabs[index].id
            let alert = NSAlert()
            alert.messageText = "“\(url.lastPathComponent)” is open in another tab"
            alert.informativeText = "Replacing it closes that tab."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard await alert.present(for: window) == .alertFirstButtonReturn, await close([otherID]) else { return false }
        }

        guard let tab = tabs.tab(id: id), savingTabIDs.insert(id).inserted else { return false }
        defer { savingTabIDs.remove(id) }
        return await write(tab, to: url, expecting: nil, overwrite: true) ?? false
    }

    /// Writes the tab's current text and records the save. Returns nil on a conflict, false if the write failed.
    private func write(_ tab: TabRecord, to url: URL, expecting expected: FileVersion?, overwrite: Bool) async -> Bool? {
        let text = tab.content
        let encoding = tab.encoding
        do {
            guard case .written(let version) = try await Self.write(text, encoding: encoding, to: url, expecting: expected, overwrite: overwrite) else { return nil }
            tabs.markTabSaved(id: tab.id, url: url, version: version, encoding: encoding, content: text)
            notify()
            return true
        } catch {
            await presentError(error, title: "Couldn’t save “\(url.lastPathComponent)”")
            return false
        }
    }

    func isSaving(_ id: UUID) -> Bool {
        savingTabIDs.contains(id)
    }

    private func askAboutConflict(title: String) async -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = "“\(title)” changed on disk"
        alert.informativeText = "It was changed by another app since you opened it."
        alert.addButton(withTitle: "Save As…")
        alert.addButton(withTitle: "Reload")
        alert.addButton(withTitle: "Overwrite").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return await alert.present(for: delegate?.window)
    }

    private func reloadFromDisk(_ id: UUID) async {
        guard let url = tabs.tab(id: id)?.fileURL else { return }
        do {
            let document = try await Self.read(url)
            guard tabs.tab(id: id) != nil else { return }
            apply(document, to: id)
        } catch {
            await presentError(error, title: "Couldn’t reload “\(url.lastPathComponent)”")
        }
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
    func itemWasTrashed(_ item: URL) {
        let affected = tabs.tabs(in: item)
        guard !affected.isEmpty else { return }
        for tab in affected where tab.dirty { tabs.markDiskFileMissing(id: tab.id) }
        let removed = tabs.closeTabs(ids: Set(affected.filter { !$0.dirty }.map(\.id)))
        notify(removed: Set(removed.map(\.id)))
    }

    // MARK: - Close

    /// Closes tabs per the close policy: unsaved files ask to save first, scratchpads with text go to the
    /// recently closed history. Cancelling or a failed save keeps every tab open.
    @discardableResult
    func close(_ ids: [UUID]) async -> Bool {
        var discarded: Set<UUID> = []
        for id in ids {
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
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(title)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t Save").hasDestructiveAction = true
        return await alert.present(for: delegate?.window)
    }

    func reopenClosedTab() async {
        guard let entry = closedTabs.popLast() else { return }
        guard let path = entry.tab.filePath else {
            var persisted = entry.tab
            if tabs.index(of: persisted.id) != nil { persisted.id = UUID() }
            tabs.insert(persisted.toTabRecord(), at: entry.index)
            return notify()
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
                tabs.insert(TabRecord(url: url, document: document), at: entry.index)
            }
            notify()
        } catch {
            await presentError(error, title: "Couldn’t reopen “\(url.lastPathComponent)”")
        }
    }

    // MARK: - Helpers

    private func presentError(_ error: any Error, title: String) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        _ = await alert.present(for: delegate?.window)
    }

    private enum WriteOutcome: Sendable {
        case written(FileVersion)
        case conflict
    }

    private static func read(_ url: URL) async throws -> LoadedDocument {
        try await Task.detached(priority: .userInitiated) { try DiskFileIO.readDocument(at: url) }.value
    }

    /// Unless overwriting, an existing file whose version isn't `expected` is a conflict. A missing file is recreated.
    private static func write(
        _ text: String,
        encoding: TextEncoding,
        to url: URL,
        expecting expected: FileVersion?,
        overwrite: Bool
    ) async throws -> WriteOutcome {
        try await Task.detached(priority: .userInitiated) {
            if !overwrite, let current = DiskFileIO.currentVersion(of: url), current != expected {
                return .conflict
            }
            return .written(try DiskFileIO.writeDocument(text, encoding: encoding, to: url))
        }.value
    }
}

extension NSAlert {
    /// As a sheet on a visible window, otherwise app-modal.
    func present(for window: NSWindow?) async -> NSApplication.ModalResponse {
        if let window, window.isVisible {
            return await beginSheetModal(for: window)
        }
        return runModal()
    }
}
