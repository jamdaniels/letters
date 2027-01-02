import Foundation

public enum SettingsStore {
    public static func defaultURL() -> URL {
        SessionStore.defaultDirectory().appending(path: "settings.json", directoryHint: .notDirectory)
    }

    /// The settings as last saved. For the Quick Look extension, whose own Application Support folder is in its sandbox.
    public static func userSettings() -> Settings {
        let url = SessionStore.userHome?.appending(path: "Library/Application Support/\(AppIdentity.name)/settings.json")
        return url.flatMap(load) ?? Settings()
    }

    /// Nil if the file is missing or not valid JSON.
    public static func load(from url: URL) -> Settings? {
        try? JSONDecoder().decode(Settings.self, from: Data(contentsOf: url))
    }

    /// If the file isn't valid JSON, a copy of it is kept. Without the copy, the file stays as it is.
    public static func save(_ settings: Settings, to url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path), load(from: url) == nil {
            _ = try SessionStore.preserveDamaged(url)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: url, options: .atomic)
    }
}
