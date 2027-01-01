import Foundation

/// Canonical file identity: exact path (never trimmed), standardized and with symlinks resolved.
public enum FileIdentity {
    public static func key(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Paths differing only in case are the same file if they share a file identifier (case-insensitive volumes).
    public static func isSame(_ lhs: URL, _ rhs: URL) -> Bool {
        let (l, r) = (key(for: lhs), key(for: rhs))
        guard l != r else { return true }
        guard l.caseInsensitiveCompare(r) == .orderedSame,
              let a = fileIdentifier(atPath: l), let b = fileIdentifier(atPath: r)
        else { return false }
        return a.isEqual(b)
    }

    /// Whether `url` is `item` or lies inside it. A symlink counts as the link itself, not as its target.
    public static func contains(_ item: URL, _ url: URL) -> Bool {
        locate(item, in: url) != nil
    }

    /// Where `url` is after `item`, which is `url` itself or a folder above it, was renamed. Nil if it isn't affected.
    public static func url(_ url: URL, afterRenaming item: URL, to name: String) -> URL? {
        locate(item, in: url).map { parent, rest in
            rest.reduce(parent.appending(path: name)) { $0.appending(path: $1) }
        }
    }

    /// Splits `url` at `item`, which may be gone by now: only the folder containing it is looked up.
    private static func locate(_ item: URL, in url: URL) -> (parent: URL, rest: ArraySlice<String>)? {
        let name = item.lastPathComponent
        let itemParent = item.deletingLastPathComponent()
        let components = url.pathComponents
        for index in components.indices.dropFirst() where components[index].caseInsensitiveCompare(name) == .orderedSame {
            let parent = URL(fileURLWithPath: NSString.path(withComponents: Array(components[..<index])), isDirectory: true)
            if isSame(parent, itemParent), components[index] == name || !isCaseSensitive(parent) {
                return (parent, components[(index + 1)...])
            }
        }
        return nil
    }

    private static func isCaseSensitive(_ folder: URL) -> Bool {
        (try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) ?? true
    }

    private static func fileIdentifier(atPath path: String) -> (any NSObjectProtocol)? {
        try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
    }
}

extension URL {
    /// The folder that a link leads to. Other URLs stay as they are.
    public var followingFolderLink: URL {
        guard (try? resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true else { return self }
        let target = resolvingSymlinksInPath()
        guard (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return self }
        return URL(fileURLWithPath: target.path, isDirectory: true)
    }
}

public struct TabRecord: Equatable, Identifiable, Sendable {
    public let id: UUID
    public private(set) var content: String
    public private(set) var filePath: String?
    /// Only disk-backed tabs can be dirty; scratchpads live in the session.
    public private(set) var dirty: Bool
    /// Last content known to match the file on disk, used to recompute `dirty` exactly (e.g. after Undo).
    public private(set) var diskSnapshot: String?
    public private(set) var diskVersion: FileVersion?
    public private(set) var encoding: TextEncoding
    /// Opened by a single click in the sidebar: the next file previewed replaces it. Editing or saving keeps it.
    public private(set) var isPreview: Bool
    /// The file is an image: the tab has no text and is never saved. Kept with the tab, not derived from the name,
    /// so an image renamed to ".txt" can't be overwritten with text.
    public private(set) var isImage: Bool
    /// The documentation inside the app: always shown in View mode and never saved.
    public let isReadOnly: Bool
    /// The file is gone, and the text is as it was in the file. If the file comes back, the tab follows it.
    public private(set) var isMissingUnedited: Bool

    public init(
        id: UUID = UUID(),
        content: String = "",
        filePath: String? = nil,
        dirty: Bool = false,
        diskSnapshot: String? = nil,
        diskVersion: FileVersion? = nil,
        encoding: TextEncoding = .utf8,
        isPreview: Bool = false,
        isImage: Bool = false,
        isReadOnly: Bool = false,
        isMissingUnedited: Bool = false
    ) {
        self.id = id
        self.content = content
        self.filePath = filePath?.isEmpty == false ? filePath : nil
        self.isImage = self.filePath != nil && isImage
        self.isReadOnly = self.filePath != nil && isReadOnly
        self.dirty = self.filePath != nil && !self.isImage && !self.isReadOnly && dirty
        self.diskSnapshot = diskSnapshot
        self.diskVersion = diskVersion
        self.encoding = encoding
        self.isPreview = self.filePath != nil && !self.dirty && isPreview
        self.isMissingUnedited = self.dirty && isMissingUnedited
    }

    /// A clean tab linked to the document read from `url`.
    public init(url: URL, document: LoadedDocument, id: UUID = UUID(), isPreview: Bool = false, isReadOnly: Bool = false) {
        self.init(
            id: id,
            content: document.text,
            filePath: url.standardizedFileURL.path,
            diskSnapshot: document.text,
            diskVersion: document.version,
            encoding: document.encoding,
            isPreview: isPreview,
            isImage: document.isImage,
            isReadOnly: isReadOnly
        )
    }

    public var canSave: Bool { !isImage && !isReadOnly }

    /// The file, if it is the user's own and not one inside the app.
    public var userFileURL: URL? { isReadOnly ? nil : fileURL }

    /// The file's name, or for a scratchpad the start of its first line with text. Display only; never used for
    /// file identity.
    public var title: String {
        filePath.map { ($0 as NSString).lastPathComponent } ?? Self.firstLine(of: content) ?? LettersDefaults.tabTitle
    }

    private static let nonWhitespace = CharacterSet.whitespacesAndNewlines.inverted

    /// Runs on every edit, so it only looks at the first `maxTitleLength` UTF-16 units after leading whitespace.
    private static func firstLine(of content: String) -> String? {
        let text = content as NSString
        let start = text.rangeOfCharacter(from: nonWhitespace).location
        guard start != NSNotFound else { return nil }
        let length = min(LettersDefaults.maxTitleLength, text.length - start)
        let range = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: length))
        return text.substring(with: range)
            .prefix { !$0.isNewline }
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    public var isUntouchedUntitled: Bool {
        filePath == nil && content.isEmpty
    }

    public var fileURL: URL? {
        filePath.map { URL(fileURLWithPath: $0) }
    }

    public func isLinked(to url: URL) -> Bool {
        fileURL.map { FileIdentity.isSame($0, url) } ?? false
    }

    public var suggestedSaveFilename: String {
        guard filePath == nil else { return title }
        let name = title
            .replacing(/[\/:]/, with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return "\(name.isEmpty ? LettersDefaults.tabTitle : name).txt"
    }

    /// Turns a preview into a regular tab.
    public mutating func keep() {
        isPreview = false
    }

    public mutating func updateContent(_ newContent: String) {
        content = newContent
        isPreview = false
        isMissingUnedited = false
        recomputeDirty()
    }

    /// Records a successful write of `savedContent`. Later edits stay dirty.
    public mutating func markSaved(to url: URL, version: FileVersion?, encoding: TextEncoding, content savedContent: String) {
        filePath = url.standardizedFileURL.path
        isPreview = false
        isMissingUnedited = false
        diskSnapshot = savedContent
        diskVersion = version
        self.encoding = encoding
        recomputeDirty()
    }

    /// Follows the file after it or a folder above it was renamed. Returns false if it isn't affected.
    mutating func followRename(of item: URL, to name: String) -> Bool {
        guard let url = fileURL.flatMap({ FileIdentity.url($0, afterRenaming: item, to: name) }) else { return false }
        filePath = url.path
        return true
    }

    /// The file is somewhere else now.
    mutating func relink(to url: URL) {
        filePath = url.standardizedFileURL.path
    }

    /// Replaces the content with the disk contents; the tab becomes clean.
    public mutating func reload(from document: LoadedDocument) {
        content = document.text
        isImage = filePath != nil && document.isImage
        updateDiskBaseline(from: document)
    }

    /// Updates what is known about the disk file without touching the content (e.g. a restored unsaved draft).
    public mutating func updateDiskBaseline(from document: LoadedDocument) {
        isMissingUnedited = false
        diskSnapshot = document.isImage == isImage ? document.text : nil
        diskVersion = document.version
        encoding = document.encoding
        recomputeDirty()
    }

    /// The linked file is gone: the content is now the only copy, so the tab stays dirty until saved again.
    /// The last known version is kept so a file that reappears changed is reported as a conflict if the tab has edits.
    public mutating func markDiskFileMissing() {
        if !dirty, !isImage { isMissingUnedited = true }
        diskSnapshot = nil
        recomputeDirty()
        if dirty { isPreview = false }
    }

    private mutating func recomputeDirty() {
        guard filePath != nil, !isImage, !isReadOnly else {
            dirty = false
            return
        }
        guard let diskSnapshot else {
            dirty = true
            return
        }
        // Exact comparison (no Unicode normalization, unlike `==`); the UTF-16 length check (O(1) for bridged and
        // breadcrumbed strings) keeps typing cheap in the common case.
        dirty = content.utf16.count != diskSnapshot.utf16.count || !(content as NSString).isEqual(to: diskSnapshot)
    }
}
