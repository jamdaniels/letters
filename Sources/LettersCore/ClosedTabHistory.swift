import Foundation

/// Persisted history of closed tabs for Reopen Closed Tab (most recent last). File references are bounded to
/// `limit`; scratchpad drafts are never dropped automatically because the history holds their only copy.
public struct ClosedTabHistory: Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        /// Scratchpads keep their content; disk files are stored as a path reference (empty content, clean).
        public let tab: PersistedTab
        public let index: Int

        public var isFileReference: Bool { tab.filePath != nil }
    }

    public static let limit = 20

    public private(set) var entries: [Entry]

    public init(entries: [Entry] = []) {
        self.entries = entries
        evictOldFileReferences()
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// Records a closed tab. Empty scratchpads are not worth remembering, and the documentation has its own menu item.
    public mutating func push(_ tab: TabRecord, index: Int) {
        guard !tab.isReadOnly else { return }
        let persisted: PersistedTab
        if let path = tab.filePath {
            persisted = PersistedTab(id: tab.id, content: "", filePath: path, encoding: tab.encoding)
        } else if !tab.content.isEmpty {
            persisted = PersistedTab(tab)
        } else {
            return
        }
        entries.append(Entry(tab: persisted, index: index))
        evictOldFileReferences()
    }

    /// Adds the drafts of another window as the oldest entries, unless they are already here.
    public mutating func addDrafts(from other: ClosedTabHistory) {
        let known = Set(entries.map(\.tab.id))
        entries.insert(contentsOf: other.entries.filter { !$0.isFileReference && !known.contains($0.tab.id) }, at: 0)
    }

    /// Keeps closed files reopenable after `item`, a file or a folder, was renamed.
    public mutating func followRename(of item: URL, to name: String) {
        entries = entries.map { entry in
            guard let path = entry.tab.filePath, let url = FileIdentity.url(URL(fileURLWithPath: path), afterRenaming: item, to: name) else { return entry }
            var tab = entry.tab
            tab.filePath = url.path
            return Entry(tab: tab, index: entry.index)
        }
    }

    public mutating func popLast() -> Entry? {
        entries.popLast()
    }

    private mutating func evictOldFileReferences() {
        while entries.count(where: \.isFileReference) > Self.limit, let oldest = entries.firstIndex(where: \.isFileReference) {
            entries.remove(at: oldest)
        }
    }
}

extension ClosedTabHistory: Encodable {
    public func encode(to encoder: any Encoder) throws {
        try entries.encode(to: encoder)
    }
}
