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

    public static func save(_ settings: Settings, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: url, options: .atomic)
    }
}
