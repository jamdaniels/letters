import Cocoa
import Sparkle

/// Updates through Sparkle, with its standard windows. The feed and the key that signs updates are in Info.plist, which
/// only release.sh includes; other builds have no updater.
@MainActor
final class Updater {
    static let shared = Updater()

    let isAvailable = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil
    private lazy var controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)

    /// Asks once whether it may look for updates by itself, at the second launch.
    func start() {
        guard isAvailable else { return }
        controller.startUpdater()
    }

    var checksAutomatically: Bool {
        get { isAvailable && controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    /// Nil if the app has no updater. Sparkle turns the item off during a check.
    func makeMenuItem() -> NSMenuItem? {
        guard isAvailable else { return nil }
        let item = NSMenuItem(
            title: "Check for Updates…", action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: ""
        )
        item.target = controller
        return item
    }
}
