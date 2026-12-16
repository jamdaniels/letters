import CLettersCore
import Cocoa

@MainActor
protocol DocumentControllerDelegate: AnyObject {
    var window: NSWindow? { get }
    /// Called after tabs changed. `replaced`: tabs whose text changed outside their editor; `removed`: closed tabs.
    func documentsDidChange(replaced: Set<UInt64>, removed: Set<UInt64>)
}

/// Opening, saving, reloading, and closing documents on top of `CoreBridge`.
/// All disk I/O runs off the main actor; completions re-check that their tab still exists.
@MainActor
final class DocumentController {
    private let core: CoreBridge
    weak var delegate: DocumentControllerDelegate?
    private var savingTabIDs: Set<UInt64> = []

    init(core: CoreBridge) {
        self.core = core
    }

    func isSaving(tabID: UInt64) -> Bool {
        savingTabIDs.contains(tabID)
    }

    private func notify(replaced: Set<UInt64> = [], removed: Set<UInt64> = []) {
        delegate?.documentsDidChange(replaced: replaced, removed: removed)
    }

    // MARK: - Open

    func runOpenPanel() async {
        guard let window = delegate?.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        guard await panel.beginSheetModal(for: window) == .OK else { return }
        await open(panel.urls)
    }

    func open(_ urls: [URL]) async {
        let candidates = urls.filter { url in
            guard url.isFileURL else { return false }
            let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values?.isDirectory == true { return false }
            return values?.isRegularFile ?? true
        }
        for url in candidates {
            let document: LoadedDocumentHandle
            do {
                document = try await CoreBridge.readDocument(at: url)
            } catch {
                await presentError(error, title: "Couldn’t open “\(url.lastPathComponent)”")
                continue
            }
            guard let outcome = core.openLoadedDocument(url: url, doc: document) else { continue }
            switch outcome {
            case .alreadyOpen(let tabID, _):
                notify()
                await reconcile(tabID: tabID, with: document)
            case .reusedUntouched(let tabID, _):
                notify(replaced: [tabID])
            case .appended:
                notify()
            }
        }
    }

    /// A file that is already open was opened again: pick up disk changes without silently discarding edits.
    private func reconcile(tabID id: UInt64, with document: LoadedDocumentHandle) async {
        guard let tab = core.tabSnapshot(id: id), !core.tabVersionMatches(id: id, doc: document) else { return }
        if tab.isDirty {
            let alert = NSAlert()
            alert.messageText = "“\(tab.title)” changed on disk"
            alert.informativeText = "Keep your edits or reload the file?"
            alert.addButton(withTitle: "Keep Edits")
            alert.addButton(withTitle: "Reload").hasDestructiveAction = true
            guard await alert.present(for: delegate?.window) == .alertSecondButtonReturn,
                  core.tabSnapshot(id: id) != nil else { return }
        }
        apply(document, to: id)
    }

    /// Makes the tab match the file, leaving the editor (caret, undo) alone when only the version changed.
    private func apply(_ document: LoadedDocumentHandle, to id: UInt64) {
        if core.tabContentMatches(id: id, doc: document) {
            if core.updateTabBaseline(id: id, from: document) {
                notify()
            }
        } else if core.reloadTab(id: id, from: document) {
            notify(replaced: [id])
        }
    }

    /// After restoring a session: reload clean tabs whose file changed, refresh dirty tab baselines
    /// when unchanged on disk (preserving conflict detection otherwise), and mark missing files dirty.
    func refreshRestoredTabs() async {
        let restored = core.tabsSnapshot().compactMap { tab -> (UInt64, URL, Bool)? in
            guard let url = tab.fileURL else { return nil }
            return (tab.id, url, tab.isDirty)
        }
        for (id, url, wasDirty) in restored {
            let status = await core.checkDiskStatusAsync(id: id)
            guard let tab = core.tabSnapshot(id: id), tab.filePath == url.path else { continue }
            switch status {
            case .notFileBacked, .notFound:
                continue
            case .missing:
                if core.markTabDiskMissing(id: id) {
                    notify()
                }
            case .unchanged:
                // A clean tab whose file is unchanged needs no read.
                if !wasDirty { continue }
                guard let document = try? await CoreBridge.readDocument(at: url) else { continue }
                guard core.tabSnapshot(id: id)?.filePath == url.path else { continue }
                if core.tabVersionMatches(id: id, doc: document),
                   core.updateTabBaseline(id: id, from: document) {
                    notify()
                }
            case .changed:
                // A dirty tab whose file changed since the draft keeps its old version, so Save reports the conflict.
                if wasDirty || tab.isDirty { continue }
                do {
                    let document = try await CoreBridge.readDocument(at: url)
                    guard let latest = core.tabSnapshot(id: id),
                          latest.filePath == url.path,
                          !latest.isDirty else { continue }
                    if !core.tabVersionMatches(id: id, doc: document) {
                        apply(document, to: id)
                    }
                } catch let error as CoreError where error.code == LETTERS_FILE_ERR_NOT_FOUND {
                    if core.markTabDiskMissing(id: id) {
                        notify()
                    }
                } catch {
                    continue
                }
            }
        }
    }

    // MARK: - Save

    /// Saves to the linked file (Save As for scratchpads). Returns false if cancelled or failed.
    @discardableResult
    func save(tabID id: UInt64) async -> Bool {
        guard let tab = core.tabSnapshot(id: id) else { return false }
        guard let url = tab.fileURL else { return await saveAs(tabID: id) }
        guard savingTabIDs.insert(id).inserted else { return false }
        defer { savingTabIDs.remove(id) }

        var overwrite = false
        while let currentTab = core.tabSnapshot(id: id) {
            let outcome = await core.saveTabToDiskAsync(id: id, destination: nil, overwrite: overwrite)
            switch outcome {
            case .saved:
                notify()
                return true
            case .failed(let message):
                await presentError(CoreError(message: message), title: "Couldn’t save “\(url.lastPathComponent)”")
                return false
            case .conflict:
                switch await askAboutConflict(title: currentTab.title) {
                case .alertFirstButtonReturn:
                    savingTabIDs.remove(id)
                    return await saveAs(tabID: id)
                case .alertSecondButtonReturn:
                    await reloadFromDisk(tabID: id)
                    return false
                case .alertThirdButtonReturn:
                    overwrite = true
                default:
                    return false
                }
            }
        }
        return false
    }

    @discardableResult
    func saveAs(tabID id: UInt64) async -> Bool {
        guard let window = delegate?.window, let tab = core.tabSnapshot(id: id) else { return false }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowsOtherFileTypes = true
        panel.nameFieldStringValue = tab.suggestedFilename
        panel.directoryURL = tab.fileURL?.deletingLastPathComponent()
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return false }

        if let index = core.indexOfTab(linkedTo: url, excluding: id),
           let other = core.tabSnapshot(at: index) {
            let alert = NSAlert()
            alert.messageText = "“\(url.lastPathComponent)” is open in another tab"
            alert.informativeText = "Replacing it closes that tab."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard await alert.present(for: window) == .alertFirstButtonReturn,
                  await close(tabIDs: [other.id]) else { return false }
        }

        guard core.tabSnapshot(id: id) != nil, savingTabIDs.insert(id).inserted else { return false }
        defer { savingTabIDs.remove(id) }

        switch await core.saveTabToDiskAsync(id: id, destination: url, overwrite: true) {
        case .saved:
            notify()
            return true
        case .conflict:
            return false
        case .failed(let message):
            await presentError(CoreError(message: message), title: "Couldn’t save “\(url.lastPathComponent)”")
            return false
        }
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

    private func reloadFromDisk(tabID id: UInt64) async {
        guard let url = core.tabSnapshot(id: id)?.fileURL else { return }
        do {
            let document = try await CoreBridge.readDocument(at: url)
            guard core.tabSnapshot(id: id) != nil else { return }
            apply(document, to: id)
        } catch {
            await presentError(error, title: "Couldn’t reload “\(url.lastPathComponent)”")
        }
    }

    // MARK: - Close & Reopen

    /// Closes tabs per the close policy: unsaved files ask to save first, closed tabs are recorded in
    /// history by Rust core. Cancelling or a failed save keeps every tab open.
    @discardableResult
    func close(tabIDs ids: [UInt64]) async -> Bool {
        var discarded: Set<UInt64> = []
        for id in ids {
            guard let tab = core.tabSnapshot(id: id), tab.isDirty else { continue }
            if core.selectTab(id: id) { notify() }
            switch await askToSave(title: tab.title) {
            case .alertFirstButtonReturn:
                guard await save(tabID: id) else { return false }
            case .alertThirdButtonReturn:
                discarded.insert(id)
            default:
                return false
            }
        }
        // Edits made while a save or prompt was pending must not be dropped.
        guard !ids.contains(where: { !discarded.contains($0) && core.tabSnapshot(id: $0)?.isDirty == true }) else {
            return false
        }

        let closing = Set(ids.filter { core.index(of: $0) != nil })
        guard !closing.isEmpty else { return true }
        guard core.closeTabs(ids: ids) > 0 else { return true }
        notify(removed: closing)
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
        switch core.popClosedTab() {
        case .empty:
            return
        case .reopenedScratchpad:
            notify()
        case .needsDiskLoad(let filePath, let targetIndex):
            let url = URL(fileURLWithPath: filePath)
            if let index = core.indexOfTab(linkedTo: url) {
                _ = core.selectTab(at: index)
                notify()
                return
            }
            do {
                let document = try await CoreBridge.readDocument(at: url)
                if let index = core.indexOfTab(linkedTo: url) {
                    _ = core.selectTab(at: index)
                } else {
                    _ = core.insertLoadedDocument(url: url, doc: document, at: targetIndex)
                }
                notify()
            } catch {
                await presentError(error, title: "Couldn’t reopen “\(url.lastPathComponent)”")
            }
        }
    }

    func revealInFinder(tabID id: UInt64) {
        guard let url = core.tabSnapshot(id: id)?.fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Helpers

    private func presentError(_ error: any Error, title: String) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        _ = await alert.present(for: delegate?.window)
    }
}

extension NSAlert {
    /// As a sheet on a visible window, otherwise app-modal.
    @MainActor
    func present(for window: NSWindow?) async -> NSApplication.ModalResponse {
        if let window, window.isVisible {
            return await beginSheetModal(for: window)
        }
        return runModal()
    }
}
