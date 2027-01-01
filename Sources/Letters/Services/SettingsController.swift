import Foundation
import LettersCore

/// Keeps the settings in step with `settings.json`. While the file isn't valid JSON, the last valid settings stay.
@MainActor
final class SettingsController {
    let url = SettingsStore.defaultURL()
    private(set) var settings: Settings
    /// Called when another app, or a tab in Letters, changed the settings in the file.
    var onChange: ((Settings) -> Void)?
    private var watcher: FileWatcher?

    init() {
        settings = SettingsStore.load(from: url) ?? Settings()
        createFileIfMissing()
        watcher = FileWatcher(paths: [FileIdentity.key(for: url)]) { [weak self] in self?.reload() }
    }

    func save(_ newSettings: Settings) {
        guard newSettings != settings else { return }
        settings = newSettings
        try? SettingsStore.save(newSettings, to: url)
    }

    func createFileIfMissing() {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try? SettingsStore.save(settings, to: url)
    }

    private func reload() {
        guard let saved = SettingsStore.load(from: url), saved != settings else { return }
        settings = saved
        onChange?(saved)
    }
}
