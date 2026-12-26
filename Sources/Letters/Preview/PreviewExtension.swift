import Foundation
import LettersCore

@_silgen_name("NSExtensionMain")
private func extensionMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

/// The bundles inside the app that run the same program: the Quick Look extension, and in it the service for
/// what the sandbox of the extension doesn't allow.
enum PreviewExtension {
    /// Whether this is the Quick Look extension.
    static let isRunning = Bundle.main.bundleURL.pathExtension == "appex"

    /// Whether the extension can read a file next to the previewed one without macOS asking the user for access, which
    /// would hold up the preview. It asks for the folders below and for other volumes.
    static func canRead(_ file: URL) -> Bool {
        guard let home = SessionStore.userHome?.resolvingSymlinksInPath() else { return false }
        let path = file.resolvingSymlinksInPath().pathComponents
        let guarded = ["Desktop", "Documents", "Downloads", "Library"].map { home.appending(path: $0) } + [URL(filePath: "/Volumes")]
        return !guarded.contains { path.starts(with: $0.pathComponents) }
    }

    /// Runs as one of them if the program was started from its bundle.
    static func runIfNeeded() {
        switch Bundle.main.bundleURL.pathExtension {
        case "appex": exit(extensionMain(CommandLine.argc, CommandLine.unsafeArgv))
        case "xpc": PreviewService.run()
        default: break
        }
    }
}
