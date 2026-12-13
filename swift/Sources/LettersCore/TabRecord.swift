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

    private static func fileIdentifier(atPath path: String) -> (any NSObjectProtocol)? {
        try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
    }
}

public enum CloseDisposition: Sendable {
    /// Empty scratchpad or unchanged disk file.
    case closeImmediately
    /// Disk file with unsaved changes: ask Save / Don't Save / Cancel.
    case confirmSave
    /// Scratchpad with content: close and keep it in the recently closed history.
    case keepInHistory
}

public struct TabRecord: Equatable, Identifiable, Sendable {
    public let id: UUID
    public var title: String
    public private(set) var content: String
    public private(set) var filePath: String?
    /// Only disk-backed tabs can be dirty; scratchpads live in the session.
    public private(set) var dirty: Bool
    /// Last content known to match the file on disk, used to recompute `dirty` exactly (e.g. after Undo).
    public private(set) var diskSnapshot: String?
    public private(set) var diskVersion: FileVersion?
    public private(set) var encoding: TextEncoding
    /// When the content last changed (an edit in the app, or the file's modification date when loaded from disk).
    public private(set) var editedAt: Date?

    public init(
        id: UUID = UUID(),
        title: String = LettersDefaults.tabTitle,
        content: String = "",
        filePath: String? = nil,
        dirty: Bool = false,
        diskSnapshot: String? = nil,
        diskVersion: FileVersion? = nil,
        encoding: TextEncoding = .utf8,
        editedAt: Date? = nil
    ) {
        self.id = id
        self.title = TabRecord.sanitizeTitle(title)
        self.content = content
        self.filePath = filePath?.isEmpty == false ? filePath : nil
        self.dirty = self.filePath != nil && dirty
        self.diskSnapshot = diskSnapshot
        self.diskVersion = diskVersion
        self.encoding = encoding
        self.editedAt = editedAt
    }

    /// A clean tab linked to the document read from `url`.
    public init(url: URL, document: LoadedDocument, id: UUID = UUID()) {
        self.init(
            id: id,
            title: url.lastPathComponent,
            content: document.text,
            filePath: url.standardizedFileURL.path,
            diskSnapshot: document.text,
            diskVersion: document.version,
            encoding: document.encoding,
            editedAt: document.version?.modificationDate
        )
    }

    /// Display title only; never used for file identity.
    public static func sanitizeTitle(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? LettersDefaults.tabTitle : cleaned
    }

    public var isUntouchedUntitled: Bool {
        filePath == nil && title == LettersDefaults.tabTitle && content.isEmpty
    }

    public var fileURL: URL? {
        filePath.map { URL(fileURLWithPath: $0) }
    }

    public func isLinked(to url: URL) -> Bool {
        fileURL.map { FileIdentity.isSame($0, url) } ?? false
    }

    public var closeDisposition: CloseDisposition {
        if filePath != nil { return dirty ? .confirmSave : .closeImmediately }
        return content.isEmpty ? .closeImmediately : .keepInHistory
    }

    public var suggestedSaveFilename: String {
        if let last = fileURL?.lastPathComponent, !last.isEmpty { return last }
        return title.contains(".") ? title : "\(title).txt"
    }

    public mutating func updateContent(_ newContent: String) {
        content = newContent
        editedAt = Date()
        recomputeDirty()
    }

    /// Records a successful write of `savedContent` (default: the current content). Later edits stay dirty.
    public mutating func markSaved(to url: URL, version: FileVersion?, encoding: TextEncoding, content savedContent: String? = nil) {
        if !url.lastPathComponent.isEmpty {
            title = TabRecord.sanitizeTitle(url.lastPathComponent)
        }
        filePath = url.standardizedFileURL.path
        diskSnapshot = savedContent ?? content
        diskVersion = version
        self.encoding = encoding
        recomputeDirty()
    }

    /// Replaces the content with the disk contents; the tab becomes clean.
    public mutating func reload(from document: LoadedDocument) {
        content = document.text
        editedAt = document.version?.modificationDate ?? editedAt
        updateDiskBaseline(from: document)
    }

    /// Updates what is known about the disk file without touching the content (e.g. a restored unsaved draft).
    public mutating func updateDiskBaseline(from document: LoadedDocument) {
        diskSnapshot = document.text
        diskVersion = document.version
        encoding = document.encoding
        recomputeDirty()
    }

    /// The linked file is gone: the content is now the only copy, so the tab stays dirty until saved again.
    /// The last known version is kept so a file that reappears changed is reported as a conflict.
    public mutating func markDiskFileMissing() {
        diskSnapshot = nil
        recomputeDirty()
    }

    private mutating func recomputeDirty() {
        guard filePath != nil else {
            dirty = false
            return
        }
        guard let diskSnapshot else {
            dirty = true
            return
        }
        // Byte-exact comparison; the length check keeps typing O(1) in the common case.
        dirty = content.utf8.count != diskSnapshot.utf8.count || !content.utf8.elementsEqual(diskSnapshot.utf8)
    }
}
