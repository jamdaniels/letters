import Foundation

public enum OpenFileOutcome: Equatable, Sendable {
    /// A tab is already linked to the file. It was only activated; the caller decides whether to reload.
    case alreadyOpen(index: Int)
    /// The active untouched `Untitled` tab or the preview tab (same ID) now holds the file.
    case reused(id: UUID)
    /// A new tab was appended and activated.
    case appended
}

public final class TabManager {
    public private(set) var tabs: [TabRecord]
    public private(set) var activeIndex: Int

    public init(tabs: [TabRecord] = [], activeIndex: Int = 0) {
        self.tabs = tabs.isEmpty ? [TabRecord()] : tabs
        self.activeIndex = min(max(0, activeIndex), self.tabs.count - 1)
    }

    public var activeTab: TabRecord { tabs[activeIndex] }
    public var activeTabID: UUID { tabs[activeIndex].id }

    public var hasOnlyUntouchedUntitled: Bool { tabs.count == 1 && activeTab.isUntouchedUntitled }

    public func index(of id: UUID) -> Int? {
        tabs.firstIndex { $0.id == id }
    }

    public func tab(id: UUID) -> TabRecord? {
        index(of: id).map { tabs[$0] }
    }

    private func mutateTab(id: UUID, _ body: (inout TabRecord) -> Void) {
        guard let idx = index(of: id) else { return }
        body(&tabs[idx])
    }

    public func indexOfTab(linkedTo url: URL, excluding excludedID: UUID? = nil) -> Int? {
        tabs.firstIndex { $0.id != excludedID && $0.isLinked(to: url) }
    }

    @discardableResult
    public func addNewTab() -> TabRecord {
        let tab = TabRecord()
        tabs.append(tab)
        activeIndex = tabs.count - 1
        return tab
    }

    /// Inserts `tab` at `index` (clamped) and activates it, e.g. to reopen a closed tab. It replaces an untouched
    /// `Untitled` tab that is the only one.
    public func insert(_ tab: TabRecord, at index: Int) {
        if hasOnlyUntouchedUntitled { tabs.removeAll() }
        let target = min(max(0, index), tabs.count)
        tabs.insert(tab, at: target)
        activeIndex = target
    }

    /// Appends tabs of another window, unless they are already here. The active tab stays.
    public func append(_ tabs: [TabRecord]) {
        self.tabs += tabs.filter { index(of: $0.id) == nil }
    }

    /// Moves the tab with `id` to `index` (clamped). The same tab stays active.
    @discardableResult
    public func moveTab(id: UUID, to index: Int) -> Bool {
        guard let from = self.index(of: id) else { return false }
        let target = min(max(0, index), tabs.count - 1)
        guard target != from else { return false }
        let activeID = activeTabID
        tabs.insert(tabs.remove(at: from), at: target)
        activeIndex = self.index(of: activeID) ?? 0
        return true
    }

    @discardableResult
    public func selectTab(at index: Int) -> Bool {
        guard tabs.indices.contains(index), index != activeIndex else { return false }
        activeIndex = index
        return true
    }

    @discardableResult
    public func selectTab(id: UUID) -> Bool {
        guard let idx = index(of: id) else { return false }
        return selectTab(at: idx)
    }

    /// Cmd+1…9 semantics: Cmd+9 jumps to the last tab.
    @discardableResult
    public func selectTabShortcut(number: Int) -> Bool {
        guard (1...9).contains(number) else { return false }
        return selectTab(at: number == 9 ? tabs.count - 1 : number - 1)
    }

    public func selectNextTab() {
        guard tabs.count > 1 else { return }
        activeIndex = (activeIndex + 1) % tabs.count
    }

    public func selectPreviousTab() {
        guard tabs.count > 1 else { return }
        activeIndex = (activeIndex - 1 + tabs.count) % tabs.count
    }

    /// Removes the tabs with the given IDs and returns them in tab order. Keeps the active tab if it survives;
    /// otherwise activates the next surviving tab. Removing every tab leaves a fresh `Untitled` tab.
    @discardableResult
    public func closeTabs(ids: Set<UUID>) -> [TabRecord] {
        let removed = tabs.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return [] }
        let survivorsBeforeActive = tabs[..<activeIndex].count { !ids.contains($0.id) }
        tabs.removeAll { ids.contains($0.id) }
        if tabs.isEmpty {
            tabs = [TabRecord()]
        }
        activeIndex = min(survivorsBeforeActive, tabs.count - 1)
        return removed
    }

    public func updateContent(id: UUID, content: String) {
        mutateTab(id: id) { $0.updateContent(content) }
    }

    /// Turns a preview into a regular tab. Returns false if it already was one.
    @discardableResult
    public func keepTab(id: UUID) -> Bool {
        guard tab(id: id)?.isPreview == true else { return false }
        mutateTab(id: id) { $0.keep() }
        return true
    }

    /// Opens a document read from `url`: activates a tab already linked to it (without changing its text), reuses the
    /// active untouched `Untitled` tab, or appends a new tab. A preview also reuses the tab of the previous preview.
    @discardableResult
    public func openLoadedFile(url: URL, document: LoadedDocument, preview: Bool = false) -> OpenFileOutcome {
        if let existing = indexOfTab(linkedTo: url) {
            activeIndex = existing
            if !preview { tabs[existing].keep() }
            return .alreadyOpen(index: existing)
        }
        let previewIndex = preview ? tabs.firstIndex(where: \.isPreview) : nil
        if let index = previewIndex ?? (activeTab.isUntouchedUntitled ? activeIndex : nil) {
            let id = tabs[index].id
            tabs[index] = TabRecord(url: url, document: document, id: id, isPreview: preview)
            activeIndex = index
            return .reused(id: id)
        }
        tabs.append(TabRecord(url: url, document: document, isPreview: preview))
        activeIndex = tabs.count - 1
        return .appended
    }

    public func reloadTab(id: UUID, from document: LoadedDocument) {
        mutateTab(id: id) { $0.reload(from: document) }
    }

    public func updateDiskBaseline(id: UUID, from document: LoadedDocument) {
        mutateTab(id: id) { $0.updateDiskBaseline(from: document) }
    }

    /// Keeps tabs linked to their files after `item`, a file or a folder, was renamed. Returns whether any was affected.
    public func followRename(of item: URL, to name: String) -> Bool {
        tabs.indices.reduce(false) { tabs[$1].followRename(of: item, to: name) || $0 }
    }

    /// Links the tab to the place its file was moved to.
    public func relink(id: UUID, to url: URL) {
        mutateTab(id: id) { $0.relink(to: url) }
    }

    public func tabs(in item: URL) -> [TabRecord] {
        tabs.filter { $0.fileURL.map { FileIdentity.contains(item, $0) } == true }
    }

    public func markDiskFileMissing(id: UUID) {
        mutateTab(id: id) { $0.markDiskFileMissing() }
    }

    public func markTabSaved(id: UUID, url: URL, version: FileVersion?, encoding: TextEncoding, content: String? = nil) {
        mutateTab(id: id) { $0.markSaved(to: url, version: version, encoding: encoding, content: content) }
    }
}
