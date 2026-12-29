import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum TextEncoding: String, Codable, Sendable {
    case utf8
    case utf8BOM
    case utf16LE
    case utf16BE

    fileprivate static let utf8BOMBytes: [UInt8] = [0xEF, 0xBB, 0xBF]
    fileprivate static let utf16LEBOMBytes: [UInt8] = [0xFF, 0xFE]
    fileprivate static let utf16BEBOMBytes: [UInt8] = [0xFE, 0xFF]
}

public enum DocumentError: LocalizedError, Equatable, Sendable {
    case unsupportedEncoding
    case binaryContent
    case unreadableImage
    case hugeImage
    case folderMissing

    public var errorDescription: String? {
        switch self {
        case .unsupportedEncoding: "Letters can only open UTF-8 or UTF-16 plain-text files."
        case .binaryContent: "This file isn’t plain text."
        case .unreadableImage: "This image is damaged or in a format Letters can’t show."
        case .hugeImage: "This image has too many pixels for Letters to show."
        case .folderMissing: "The folder containing this file no longer exists."
        }
    }
}

public enum FileNameError: LocalizedError, Equatable, Sendable {
    case taken(String)
    case separator
    case leadingDot
    case invalid

    public var errorDescription: String? {
        switch self {
        case .taken(let name): "The name “\(name)” is already taken. Choose a different name."
        case .separator: "A name can’t contain “/” or “:”."
        case .leadingDot: "A name can’t start with a dot, because the file would be hidden."
        case .invalid: "This name can’t be used. It may be too long."
        }
    }
}

/// Identifies a file's on-disk state so external changes can be detected before overwriting it.
public struct FileVersion: Codable, Equatable, Sendable {
    public var modificationDate: Date
    public var size: Int64

    public init(modificationDate: Date, size: Int64) {
        self.modificationDate = modificationDate
        self.size = size
    }

    private enum CodingKeys: String, CodingKey {
        case modificationDate = "modification_date"
        case size
    }
}

public struct LoadedDocument: Equatable, Sendable {
    public let text: String
    public let encoding: TextEncoding
    public let version: FileVersion?
    /// Images have no text; they are drawn from their file.
    public let isImage: Bool

    public init(text: String, encoding: TextEncoding = .utf8, version: FileVersion? = nil, isImage: Bool = false) {
        self.text = text
        self.encoding = encoding
        self.version = version
        self.isImage = isImage
    }
}

/// Explicit document I/O, used only for user-initiated open, reload and save. Safe to call off the main thread.
public enum DiskFileIO {
    public static func readDocument(at url: URL) throws -> LoadedDocument {
        // Stat before reading: a change in between then shows up as a conflict instead of going unnoticed.
        let version = currentVersion(of: url)
        if isImage(fileName: url.lastPathComponent) {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { throw DocumentError.unreadableImage }
            return LoadedDocument(text: "", version: version, isImage: true)
        }
        let (text, encoding) = try decode(Data(contentsOf: url))
        return LoadedDocument(text: text, encoding: encoding, version: version)
    }

    /// By its name. SVG files are text.
    public static func isImage(fileName: String) -> Bool {
        guard let type = UTType(filenameExtension: (fileName as NSString).pathExtension) else { return false }
        return type.conforms(to: .image) && !type.conforms(to: .text)
    }

    /// A file an HTML page uses and its MIME type. Nil outside `folders`, also through a symlink.
    public static func readPageResource(at url: URL, in folders: [URL]) -> (Data, String)? {
        let file = url.standardizedFileURL.resolvingSymlinksInPath()
        guard folders.contains(where: { file.pathComponents.starts(with: $0.standardizedFileURL.resolvingSymlinksInPath().pathComponents) }),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let data = try? Data(contentsOf: file)
        else { return nil }
        return (data, UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream")
    }

    /// An image file for the helper. Nil for anything but a file: devices and pipes never end.
    public static func readImage(at url: URL, maxBytes: Int) -> Data? {
        let file = url.resolvingSymlinksInPath()
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
              let size = values.fileSize, size <= maxBytes else { return nil }
        return try? Data(contentsOf: file)
    }

    /// Nil if the image doesn't tell.
    public static func pixelCount(of source: CGImageSource) -> Double? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double, let height = properties[kCGImagePropertyPixelHeight] as? Double else { return nil }
        return width * height
    }

    /// Whether an image has more pixels than fit in memory well: a small file can stand for many gigabytes.
    public static func isTooLargeToShow(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let pixels = pixelCount(of: source) else { return false }
        return pixels > 250_000_000
    }

    /// Writes through symlinks so the link itself stays in place. Never recreates a missing folder.
    @discardableResult
    public static func writeDocument(_ text: String, encoding: TextEncoding, to url: URL) throws -> FileVersion {
        let target = try writeTarget(of: url)
        guard FileManager.default.fileExists(atPath: target.deletingLastPathComponent().path) else { throw DocumentError.folderMissing }
        try replaceContents(of: target, with: encode(text, as: encoding))
        guard let version = currentVersion(of: url) else { throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: url]) }
        return version
    }

    /// The file a link leads to, also if it is missing: `resolvingSymlinksInPath` stops at the link then.
    private static func writeTarget(of url: URL) throws -> URL {
        var target = url.resolvingSymlinksInPath()
        // More are a circle; the system has the same limit.
        for _ in 0..<32 {
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: target.path) else { return target }
            target = URL(filePath: destination, relativeTo: target.deletingLastPathComponent()).absoluteURL.resolvingSymlinksInPath()
        }
        throw POSIXError(.ELOOP)
    }

    /// Atomic like `Data.write(options: .atomic)`, but an existing file keeps its creation date, Finder tags and
    /// other extended attributes.
    private static func replaceContents(of url: URL, with data: Data) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { return try data.write(to: url, options: .atomic) }
        let directory = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? fileManager.removeItem(at: directory) }
        let replacement = directory.appending(path: url.lastPathComponent, directoryHint: .notDirectory)
        try data.write(to: replacement)
        _ = try fileManager.replaceItemAt(url, withItemAt: replacement)
    }

    /// Renames a file or folder in place. Never replaces another one.
    public static func rename(_ item: URL, to name: String) throws {
        guard !name.contains(where: { "/:".contains($0) }) else { throw FileNameError.separator }
        guard !name.hasPrefix(".") else { throw FileNameError.leadingDot }
        guard !name.allSatisfy(\.isWhitespace) else { throw FileNameError.invalid }
        do {
            try FileManager.default.moveItem(at: item, to: item.deletingLastPathComponent().appending(path: name))
        } catch CocoaError.fileWriteFileExists {
            throw FileNameError.taken(name)
        } catch CocoaError.fileWriteInvalidFileName {
            throw FileNameError.invalid
        }
    }

    /// Version of the file `url` points to (symlinks followed). Nil if it is missing, also when a link to it is still there.
    public static func currentVersion(of url: URL) -> FileVersion? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path),
              attributes[.type] as? FileAttributeType != .typeSymbolicLink,
              let date = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? NSNumber
        else { return nil }
        return FileVersion(modificationDate: date, size: size.int64Value)
    }

    /// What happened to an open file since `version` of it was read.
    public enum FileState: Sendable {
        case unchanged
        case changed(LoadedDocument)
        case moved(URL)
        case gone
        /// Unreadable, or being written right now.
        case unknown
    }

    /// `bookmark` finds a file that was moved. Returns a current one as well, because saving usually replaces the file.
    public static func checkFile(at url: URL, version: FileVersion?, bookmark: Data?) async -> (state: FileState, bookmark: Data?) {
        // Some apps move or delete a file before they write the new one.
        if currentVersion(of: url) == nil, bookmark != nil { try? await Task.sleep(for: .milliseconds(300)) }
        guard let current = currentVersion(of: url) else {
            return (movedFile(bookmark, from: url).map(FileState.moved) ?? .gone, bookmark)
        }
        let bookmark = try? url.bookmarkData(options: .minimalBookmark)
        guard current != version else { return (.unchanged, bookmark) }
        // A file that changes while it is read is reported again.
        guard let document = try? readDocument(at: url), document.version == currentVersion(of: url) else { return (.unknown, bookmark) }
        return (.changed(document), bookmark)
    }

    /// Where the file is now, unless it is in the Trash.
    private static func movedFile(_ bookmark: Data?, from url: URL) -> URL? {
        var isStale = false
        guard let bookmark,
              let moved = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &isStale),
              FileIdentity.key(for: moved) != FileIdentity.key(for: url), currentVersion(of: moved) != nil
        else { return nil }
        var relationship = FileManager.URLRelationship.other
        try? FileManager.default.getRelationship(&relationship, of: .trashDirectory, in: [], toItemAt: moved)
        return relationship == .contains ? nil : moved
    }

    /// The text of a file that is only looked at: long ones are cut, at a line break if there is one, and other
    /// encodings than Letters can save are read as Windows Latin.
    public static func readPreview(at url: URL, maxBytes: Int) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var data = try file.read(upToCount: maxBytes + 1) ?? Data()
        if data.count > maxBytes {
            data.removeLast(data.count - maxBytes)
            if !data.contains(0) {
                if let lineBreak = data.lastIndex(of: 0x0A) {
                    data = data[...lineBreak]
                } else if let last = data.suffix(4).lastIndex(where: { $0 & 0xC0 != 0x80 }) {
                    // The last character may be incomplete.
                    data = data[..<last]
                }
            }
        }
        do {
            return try decode(data).0
        } catch DocumentError.unsupportedEncoding {
            guard !data.contains(0), let text = String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) else { throw DocumentError.unsupportedEncoding }
            return text
        }
    }

    static func decode(_ data: Data) throws -> (String, TextEncoding) {
        let text: String?
        let encoding: TextEncoding
        let isUTF16 = data.starts(with: TextEncoding.utf16LEBOMBytes) || data.starts(with: TextEncoding.utf16BEBOMBytes)
        // Foundation would silently drop a trailing odd byte.
        guard !isUTF16 || data.count.isMultiple(of: 2) else { throw DocumentError.unsupportedEncoding }
        if data.starts(with: TextEncoding.utf16LEBOMBytes) {
            (text, encoding) = (String(data: data.dropFirst(2), encoding: .utf16LittleEndian), .utf16LE)
        } else if data.starts(with: TextEncoding.utf16BEBOMBytes) {
            (text, encoding) = (String(data: data.dropFirst(2), encoding: .utf16BigEndian), .utf16BE)
        } else if data.contains(0) {
            throw DocumentError.binaryContent
        } else if data.starts(with: TextEncoding.utf8BOMBytes) {
            (text, encoding) = (String(validating: data.dropFirst(3), as: UTF8.self), .utf8BOM)
        } else {
            (text, encoding) = (String(validating: data, as: UTF8.self), .utf8)
        }
        guard let text else { throw DocumentError.unsupportedEncoding }
        // UTF-8 was already checked above.
        guard !isUTF16 || !text.utf8.contains(0) else { throw DocumentError.binaryContent }
        return (text, encoding)
    }

    static func encode(_ text: String, as encoding: TextEncoding) -> Data {
        switch encoding {
        case .utf8: Data(text.utf8)
        case .utf8BOM: Data(TextEncoding.utf8BOMBytes + text.utf8)
        case .utf16LE: Data(TextEncoding.utf16LEBOMBytes) + text.utf16.map(\.littleEndian).withUnsafeBytes { Data($0) }
        case .utf16BE: Data(TextEncoding.utf16BEBOMBytes) + text.utf16.map(\.bigEndian).withUnsafeBytes { Data($0) }
        }
    }
}
