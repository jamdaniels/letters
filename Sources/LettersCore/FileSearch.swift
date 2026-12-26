import Foundation

/// A file that can be found by its name.
public struct SearchableFile: Equatable, Sendable {
    public let url: URL
    public let name: String
    /// Where the file is, as shown beside its name.
    public let location: String
    /// How many folders below the open one.
    let depth: Int
    /// The name's characters without case and accents.
    let keys: [UInt32]

    public init(url: URL, location: String, depth: Int = 0) {
        self.url = url
        self.name = url.lastPathComponent
        self.location = location
        self.depth = depth
        self.keys = Self.keys(name)
    }

    /// One for each character.
    static func keys(_ text: String) -> [UInt32] {
        text.map { character in
            if let ascii = character.asciiValue { return UInt32(65...90 ~= ascii ? ascii + 32 : ascii) }
            let folded = String(character).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return folded.unicodeScalars.first?.value ?? 0
        }
    }
}

public struct FileMatch: Equatable, Sendable {
    public let file: SearchableFile
    /// Characters of the name that were searched for, by their offset.
    public let positions: [Int]

    public init(file: SearchableFile, positions: [Int] = []) {
        self.file = file
        self.positions = positions
    }
}

/// Finds files by parts of their names: the characters have to be in the name in the same order, with any gaps.
public enum FileSearch {
    /// Folders full of files that tools put there.
    private static let skippedFolders: Set = ["node_modules", "bower_components", "Pods", "DerivedData", "__pycache__"]

    /// The files in a folder and the folders below it, without hidden ones and `skippedFolders`. Links to folders aren't followed, as they
    /// can lead back. Stops early if the task is cancelled.
    public static func files(in folder: URL, where isIncluded: (String) -> Bool) -> [SearchableFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .producesRelativePathURLs]
        ) else { return [] }
        var files: [SearchableFile] = []
        while !Task.isCancelled, let entry = enumerator.nextObject() as? URL {
            if entry.hasDirectoryPath, skippedFolders.contains(entry.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            guard isIncluded(entry.lastPathComponent), let values = try? entry.resourceValues(forKeys: keys) else { continue }
            let isFile = values.isSymbolicLink == true
                ? (try? entry.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                : values.isRegularFile == true
            if isFile { files.append(file(at: entry.relativePath, in: folder)) }
        }
        return files
    }

    /// A file by its path in the open folder.
    private static func file(at path: String, in folder: URL) -> SearchableFile {
        let parent = (path as NSString).deletingLastPathComponent
        return SearchableFile(
            // Built from the folder's path, so paths stay the ones the folder was opened with.
            url: folder.appending(path: path, directoryHint: .notDirectory),
            location: parent.isEmpty ? folder.lastPathComponent : parent,
            depth: parent.isEmpty ? 0 : (parent as NSString).pathComponents.count
        )
    }

    /// A file that may be in the open folder or anywhere else.
    public static func file(_ url: URL, folder: URL?) -> SearchableFile {
        if let folder {
            for (path, parent) in [(url.path, folder.path), (FileIdentity.key(for: url), FileIdentity.key(for: folder))] {
                let prefix = parent == "/" ? parent : parent + "/"
                if path.hasPrefix(prefix) { return file(at: String(path.dropFirst(prefix.count)), in: folder) }
            }
        }
        return SearchableFile(url: url, location: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
    }

    /// The best matches first. Of equally good ones, `recent` files come first, then those less deep in the folder.
    public static func search(_ query: String, recent: [SearchableFile], files: [SearchableFile], limit: Int = 100) -> [FileMatch] {
        let query = SearchableFile.keys(query.filter { !$0.isWhitespace })
        guard !query.isEmpty else { return [] }
        let recentPaths = Set(recent.map(\.url.path))
        var found: [(file: SearchableFile, path: String, score: Int, order: Int)] = []
        for (index, file) in recent.enumerated() {
            if let score = match(query, file)?.score { found.append((file, file.url.path, score, index)) }
        }
        for (index, file) in files.enumerated() {
            if index.isMultiple(of: 1000), Task.isCancelled { return [] }
            guard contains(query, file.keys) else { continue }
            let path = file.url.path
            guard !recentPaths.contains(path), let score = match(query, file)?.score else { continue }
            found.append((file, path, score, recent.count + file.depth))
        }
        found.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.order != $1.order { return $0.order < $1.order }
            if $0.file.keys.count != $1.file.keys.count { return $0.file.keys.count < $1.file.keys.count }
            return $0.path < $1.path
        }
        return found.prefix(limit).map { FileMatch(file: $0.file, positions: match(query, $0.file)?.positions ?? []) }
    }

    private static func contains(_ query: [UInt32], _ keys: [UInt32]) -> Bool {
        var next = 0
        for key in keys where key == query[next] {
            next += 1
            if next == query.count { return true }
        }
        return false
    }

    /// The best way to find the query in the name: starts of words and characters in a row count more, gaps count less.
    private static func match(_ query: [UInt32], _ file: SearchableFile) -> (score: Int, positions: [Int])? {
        let keys = file.keys
        guard contains(query, keys) else { return nil }
        let characters = Array(file.name)
        let bonuses = characters.indices.map { index in
            if index == 0 { return 12 }
            let (previous, character) = (characters[index - 1], characters[index])
            let isWordStart = character.isLetter && (!previous.isLetter || character.isUppercase && previous.isLowercase)
                || character.isNumber && !previous.isNumber
            return isWordStart ? 8 : 0
        }
        let none = Int.min / 2
        // For each character of the query, the best score if it is found at each place, and the place of the one before.
        var scores = [Int](repeating: none, count: query.count * keys.count)
        var origins = [Int](repeating: -1, count: scores.count)
        for row in query.indices {
            // The best place before the last one, by its score with the gap up to here.
            var (best, bestPlace) = (none, -1)
            for place in keys.indices {
                if row > 0, place > 1 {
                    let score = scores[(row - 1) * keys.count + place - 2]
                    if score > none, score + place - 2 > best { (best, bestPlace) = (score + place - 2, place - 2) }
                }
                guard keys[place] == query[row] else { continue }
                var (score, origin) = (none, -1)
                if row == 0 {
                    score = -min(place, 6)
                } else {
                    let adjacent = place > 0 ? scores[(row - 1) * keys.count + place - 1] : none
                    if adjacent > none { (score, origin) = (adjacent + 6, place - 1) }
                    if best > none, best - place + 1 > score { (score, origin) = (best - place + 1, bestPlace) }
                }
                guard score > none else { continue }
                scores[row * keys.count + place] = score + bonuses[place]
                origins[row * keys.count + place] = origin
            }
        }
        let last = (query.count - 1) * keys.count
        guard var place = keys.indices.max(by: { scores[last + $0] < scores[last + $1] }), scores[last + place] > none else { return nil }
        let score = scores[last + place]
        var positions: [Int] = []
        for row in query.indices.reversed() {
            positions.append(place)
            place = origins[row * keys.count + place]
        }
        return (score, positions.reversed())
    }
}
