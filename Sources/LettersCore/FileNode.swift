import Foundation

/// A file or folder in the sidebar's tree. Folders read their contents when first asked for them; a refresh keeps
/// the nodes that are still there, so the tree keeps its expanded folders and selection.
public final class FileNode {
    public let url: URL
    public let name: String
    public let isDirectory: Bool
    private var loadedChildren: [FileNode]?

    public init(url: URL, isDirectory: Bool = true) {
        self.url = url
        self.name = url.lastPathComponent
        self.isDirectory = isDirectory
    }

    /// Folders first, then by name like Finder.
    public var children: [FileNode] {
        if let loadedChildren { return loadedChildren }
        let children = isDirectory ? readChildren(reusing: []) : []
        loadedChildren = children
        return children
    }

    /// Re-reads every folder loaded so far and returns those whose list of children changed, parents first.
    public func refresh() -> [FileNode] {
        guard isDirectory, let old = loadedChildren else { return [] }
        let new = readChildren(reusing: old)
        loadedChildren = new
        let isSame = new.count == old.count && zip(new, old).allSatisfy { $0 === $1 }
        return (isSame ? [] : [self]) + new.flatMap { $0.refresh() }
    }

    /// The node of `target` if it and all folders above it are loaded.
    public func loadedNode(for target: URL) -> FileNode? {
        let path = target.path
        if url.path == path { return self }
        guard path.hasPrefix(url.path == "/" ? "/" : url.path + "/") else { return nil }
        return loadedChildren?.lazy.compactMap { $0.loadedNode(for: target) }.first
    }

    private func readChildren(reusing old: [FileNode]) -> [FileNode] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let entries = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        let known = Dictionary(old.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let nodes = entries.map { entry in
            let values = try? entry.resourceValues(forKeys: keys)
            var isDirectory = values?.isDirectory == true
            if values?.isSymbolicLink == true {
                isDirectory = (try? entry.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            if let node = known[entry.lastPathComponent], node.isDirectory == isDirectory { return node }
            // Built from the parent's path, so paths stay the ones the folder was opened with.
            return FileNode(url: url.appending(path: entry.lastPathComponent, directoryHint: isDirectory ? .isDirectory : .notDirectory), isDirectory: isDirectory)
        }
        // Usually nothing changed, and `old` is sorted.
        if nodes.count == old.count, nodes.allSatisfy({ known[$0.name] === $0 }) { return old }
        return nodes.sorted {
            $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
