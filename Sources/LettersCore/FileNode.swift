import Foundation

/// A file or folder in the sidebar's tree. Folders read their contents when first asked for them; a refresh keeps
/// the nodes that are still there, so the tree keeps its expanded folders and selection.
public final class FileNode {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    private var sort: SidebarSort
    private var lastEdited: Date
    /// `lastEdited` as of the last sorting, so that files don't move whenever they are saved.
    private var sortedDate: Date
    private var loadedChildren: [FileNode]?

    public init(url: URL, isDirectory: Bool = true, sort: SidebarSort = .name, lastEdited: Date = .distantPast) {
        self.url = url
        self.name = url.lastPathComponent
        self.isDirectory = isDirectory
        self.sort = sort
        self.lastEdited = lastEdited
        sortedDate = lastEdited
    }

    /// Folders first and by name like Finder, then the files in the chosen order.
    public var children: [FileNode] {
        if let loadedChildren { return loadedChildren }
        let children = isDirectory ? readChildren(reusing: []) : []
        loadedChildren = children
        return children
    }

    /// Re-reads every folder loaded so far and returns those whose list of children changed, parents first.
    /// Files that were already there keep their order.
    public func refresh() -> [FileNode] {
        guard isDirectory, let old = loadedChildren else { return [] }
        return replace(old, with: readChildren(reusing: old)) { $0.refresh() }
    }

    /// Whether a loaded file was edited since the last sorting.
    public var hasNewDates: Bool {
        loadedChildren?.contains { $0.isDirectory ? $0.hasNewDates : $0.lastEdited != $0.sortedDate } ?? false
    }

    /// Sorts everything loaded so far by the dates of the last refresh. Returns the same as `refresh`.
    public func sort(by sort: SidebarSort) -> [FileNode] {
        self.sort = sort
        guard let old = loadedChildren else { return [] }
        old.forEach { $0.sortedDate = $0.lastEdited }
        return replace(old, with: sorted(old)) { $0.sort(by: sort) }
    }

    private func replace(_ old: [FileNode], with new: [FileNode], then update: (FileNode) -> [FileNode]) -> [FileNode] {
        loadedChildren = new
        let isSame = new.count == old.count && zip(new, old).allSatisfy { $0 === $1 }
        return (isSame ? [] : [self]) + new.flatMap(update)
    }

    /// The node of `target` if it and all folders above it are loaded.
    public func loadedNode(for target: URL) -> FileNode? {
        let path = target.path
        if url.path == path { return self }
        guard path.hasPrefix(url.path == "/" ? "/" : url.path + "/") else { return nil }
        for child in loadedChildren ?? [] {
            if let node = child.loadedNode(for: target) { return node }
        }
        return nil
    }

    private func readChildren(reusing old: [FileNode]) -> [FileNode] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let entries = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        let known = Dictionary(old.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let nodes = entries.map { entry in
            var values = try? entry.resourceValues(forKeys: keys)
            if values?.isSymbolicLink == true { values = try? entry.resolvingSymlinksInPath().resourceValues(forKeys: keys) }
            let isDirectory = values?.isDirectory == true
            let lastEdited = values?.contentModificationDate ?? .distantPast
            if let node = known[entry.lastPathComponent], node.isDirectory == isDirectory {
                node.lastEdited = lastEdited
                return node
            }
            // Built from the parent's path, so paths stay the ones the folder was opened with.
            let url = url.appending(path: entry.lastPathComponent, directoryHint: isDirectory ? .isDirectory : .notDirectory)
            return FileNode(url: url, isDirectory: isDirectory, sort: sort, lastEdited: lastEdited)
        }
        // Usually nothing changed, and `old` is sorted.
        if nodes.count == old.count, nodes.allSatisfy({ known[$0.name] === $0 }) { return old }
        return sorted(nodes)
    }

    private func sorted(_ nodes: [FileNode]) -> [FileNode] {
        nodes.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            if sort == .lastEdited, !$0.isDirectory, $0.sortedDate != $1.sortedDate { return $0.sortedDate > $1.sortedDate }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
