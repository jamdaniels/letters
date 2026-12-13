import Foundation

public enum SessionLoadStatus: Sendable {
    /// No session file yet.
    case fresh
    case loaded
    /// Imported read-only from the shared legacy `session.json`.
    case importedLegacy
    /// The session file was damaged or missing. Its valid entries, or the last good backup, were loaded.
    case recovered(skippedEntries: Int)
    /// The session file could not be read or decoded and no backup worked.
    case failed(any Error)
}

public struct SessionLoadResult: Sendable {
    public let session: SessionData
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
        URL.applicationSupportDirectory.appending(path: "Letters", directoryHint: .isDirectory)
    }

    public static func defaultSessionURL() -> URL {
        defaultDirectory().appending(path: "swift-session.json", directoryHint: .notDirectory)
    }

    /// Session shared by older Letters prototypes. Only ever read.
    public static func legacySessionURL() -> URL {
        defaultDirectory().appending(path: "session.json", directoryHint: .notDirectory)
    }

    static func backupURL(for url: URL) -> URL {
        sibling(of: url, suffix: "backup")
    }

    public static func load(from url: URL = defaultSessionURL(), legacyURL: URL? = legacySessionURL()) -> SessionLoadResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            if let backup = try? decode(Data(contentsOf: backupURL(for: url))) {
                return SessionLoadResult(session: backup, status: .recovered(skippedEntries: backup.skippedEntries), damagedCopyURL: nil)
            }
            if let legacyURL, let legacy = try? decode(Data(contentsOf: legacyURL)) {
                return SessionLoadResult(session: legacy, status: .importedLegacy, damagedCopyURL: nil)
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
        try? data.write(to: backupURL(for: url), options: .atomic)
        return SessionLoadResult(session: session, status: .loaded, damagedCopyURL: nil)
    }

    /// Atomically writes the session to `url` only; never touches linked documents.
    public static func save(_ session: SessionData, to url: URL = defaultSessionURL()) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(session).write(to: url, options: .atomic)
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
