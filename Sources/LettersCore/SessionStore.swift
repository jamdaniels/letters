import CryptoKit
import Foundation

public enum SessionLoadStatus: Sendable {
    /// No session file yet.
    case fresh
    case loaded
    /// The session file was damaged or missing. Its valid entries, or the last good backup, were loaded.
    case recovered(skippedEntries: Int)
    /// The session file could not be read or decoded and no backup worked.
    case failed(any Error)
}

public struct SessionLoadResult: Sendable {
    public var session: SessionData
    public let status: SessionLoadStatus
    /// Copy of the damaged session file, if one was made.
    public let damagedCopyURL: URL?

    /// False when a damaged session file could not be preserved: saving would destroy it.
    public var isSafeToSave: Bool {
        if case .failed = status { damagedCopyURL != nil } else { true }
    }
}

public enum SessionStore {
    public static func defaultDirectory() -> URL {
        URL.applicationSupportDirectory.appending(path: AppIdentity.name, directoryHint: .isDirectory)
    }

    public static func defaultSessionURL() -> URL {
        defaultDirectory().appending(path: "swift-session.json", directoryHint: .notDirectory)
    }

    /// The user's own home folder, also inside a sandbox.
    public static var userHome: URL? {
        getpwuid(getuid())?.pointee.pw_dir.map { URL(filePath: String(cString: $0), directoryHint: .isDirectory) }
    }

    /// The settings as last saved. For the Quick Look extension, whose own Application Support folder is in its sandbox.
    public static func userSettings() -> Settings {
        guard let userHome else { return Settings() }
        return settings(at: userHome.appending(path: "Library/Application Support/\(AppIdentity.name)/swift-session.json"))
    }

    /// The settings in a session file, or the defaults.
    static func settings(at url: URL) -> Settings {
        struct Saved: Decodable { var settings: Settings }
        return (try? JSONDecoder().decode(Saved.self, from: Data(contentsOf: url)))?.settings ?? Settings()
    }

    /// Every folder window has its own session, named after the folder's identity.
    public static func sessionURL(forFolder folder: URL, in directory: URL = defaultDirectory()) -> URL {
        let digest = SHA256.hash(data: Data(FileIdentity.key(for: folder).utf8))
        let name = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return folderSessionsDirectory(in: directory).appending(path: "\(name).json", directoryHint: .notDirectory)
    }

    /// Finds the session of `folder`, also if it was moved in Finder while its window was closed.
    public static func locateFolderSession(for folder: URL, in directory: URL = defaultDirectory()) -> URL {
        let target = sessionURL(forFolder: folder, in: directory)
        if FileManager.default.fileExists(atPath: target.path) || FileManager.default.fileExists(atPath: backupURL(for: target).path) {
            return target
        }
        for url in folderSessionURLs(in: directory) where url != target {
            guard var session = try? decode(Data(contentsOf: url)),
                  session.skippedEntries == 0,
                  let bookmark = session.window.folderBookmark,
                  let resolved = resolveFolderBookmark(bookmark),
                  FileIdentity.isSame(resolved, folder)
            else { continue }
            session.window.folder = folder.path
            session.window.folderBookmark = (try? folder.bookmarkData()) ?? bookmark
            guard (try? save(session, to: target)) != nil else { continue }
            remove(at: url)
            return target
        }
        return target
    }

    /// Resolves a saved folder bookmark without mounting volumes or showing UI.
    public static func resolveFolderBookmark(_ data: Data) -> URL? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            return nil
        }
        return url.standardizedFileURL
    }

    /// A session for another window without a folder.
    public static func newWindowSessionURL(in directory: URL = defaultDirectory()) -> URL {
        windowSessionsDirectory(in: directory).appending(path: "\(UUID().uuidString).json", directoryHint: .notDirectory)
    }

    /// Sessions of all folders, open or kept for their drafts.
    public static func folderSessionURLs(in directory: URL = defaultDirectory()) -> [URL] {
        sessionURLs(in: folderSessionsDirectory(in: directory))
    }

    /// Sessions of the open windows without a folder, besides the main window.
    public static func windowSessionURLs(in directory: URL = defaultDirectory()) -> [URL] {
        sessionURLs(in: windowSessionsDirectory(in: directory))
    }

    /// True when the session (or its backup) is a known closed folder, so launch doesn't touch or duplicate it.
    public static func isClosedFolderSession(at url: URL) -> Bool {
        let session = (try? decode(Data(contentsOf: url))) ?? (try? decode(Data(contentsOf: backupURL(for: url))))
        guard let session, session.window.folder != nil else { return false }
        return !session.window.isOpen
    }

    /// Backups and damaged copies have a longer extension.
    private static func sessionURLs(in directory: URL) -> [URL] {
        let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return (files ?? [])
            .filter { $0.pathExtension == "json" && !$0.deletingPathExtension().lastPathComponent.contains(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func folderSessionsDirectory(in directory: URL) -> URL {
        directory.appending(path: "swift-folders", directoryHint: .isDirectory)
    }

    private static func windowSessionsDirectory(in directory: URL) -> URL {
        directory.appending(path: "swift-windows", directoryHint: .isDirectory)
    }

    /// Keeps the drafts of closed folder windows with their folder after it or a folder above it was renamed.
    /// An existing session of the new path is left alone.
    public static func followRename(of item: URL, to name: String, in directory: URL = defaultDirectory()) {
        for url in folderSessionURLs(in: directory) {
            guard var session = try? decode(Data(contentsOf: url)), let folder = session.window.folder,
                  let renamed = FileIdentity.url(URL(fileURLWithPath: folder), afterRenaming: item, to: name)
            else { continue }
            let target = sessionURL(forFolder: renamed, in: directory)
            guard target != url, !FileManager.default.fileExists(atPath: target.path) else { continue }
            session.window.folder = renamed.path
            session.window.folderBookmark = (try? renamed.bookmarkData()) ?? session.window.folderBookmark
            session.recentlyClosed.followRename(of: item, to: name)
            // A damaged session stays as it is, for `load` to report.
            guard session.skippedEntries == 0, (try? save(session, to: target)) != nil else { continue }
            remove(at: url)
        }
    }

    /// Forgets a session and its backup.
    public static func remove(at url: URL) {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: backupURL(for: url))
    }

    static func backupURL(for url: URL) -> URL {
        sibling(of: url, suffix: "backup")
    }

    public static func load(from url: URL) -> SessionLoadResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            if let backup = try? decode(Data(contentsOf: backupURL(for: url))) {
                return SessionLoadResult(session: backup, status: .recovered(skippedEntries: backup.skippedEntries), damagedCopyURL: nil)
            }
            return SessionLoadResult(session: SessionData(), status: .fresh, damagedCopyURL: nil)
        }
        let data: Data
        let session: SessionData
        do {
            data = try Data(contentsOf: url)
            session = try decode(data)
        } catch {
            let copy = try? preserveDamaged(url)
            if copy != nil, let backup = try? decode(Data(contentsOf: backupURL(for: url))) {
                return SessionLoadResult(session: backup, status: .recovered(skippedEntries: backup.skippedEntries), damagedCopyURL: copy)
            }
            return SessionLoadResult(session: SessionData(), status: .failed(error), damagedCopyURL: copy)
        }
        guard session.skippedEntries == 0 else {
            do {
                let copy = try preserveDamaged(url)
                return SessionLoadResult(session: session, status: .recovered(skippedEntries: session.skippedEntries), damagedCopyURL: copy)
            } catch {
                return SessionLoadResult(session: session, status: .failed(error), damagedCopyURL: nil)
            }
        }
        try? writePrivately(data, to: backupURL(for: url))
        return SessionLoadResult(session: session, status: .loaded, damagedCopyURL: nil)
    }

    /// Atomically writes the session to `url` only; never touches linked documents.
    public static func save(_ session: SessionData, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try writePrivately(encoder.encode(session), to: url)
    }

    /// Sessions hold unsaved drafts, so only the user may read them.
    private static func writePrivately(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func decode(_ data: Data) throws -> SessionData {
        try JSONDecoder().decode(SessionData.self, from: data)
    }

    private static func preserveDamaged(_ url: URL) throws -> URL {
        let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
        var copy = sibling(of: url, suffix: "damaged-\(stamp)")
        var attempt = 1
        while FileManager.default.fileExists(atPath: copy.path) {
            attempt += 1
            copy = sibling(of: url, suffix: "damaged-\(stamp)-\(attempt)")
        }
        try FileManager.default.copyItem(at: url, to: copy)
        return copy
    }

    private static func sibling(of url: URL, suffix: String) -> URL {
        url.deletingLastPathComponent()
            .appending(path: "\(url.deletingPathExtension().lastPathComponent).\(suffix).\(url.pathExtension)", directoryHint: .notDirectory)
    }
}
