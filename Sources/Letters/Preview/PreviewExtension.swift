import Foundation
import LettersCore

@_silgen_name("NSExtensionMain")
private func extensionMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

/// The Quick Look extension inside the app. It is the same program, started by the system in a sandbox.
enum PreviewExtension {
    /// Whether this process is the extension.
    static let isRunning = Bundle.main.bundleURL.pathExtension == "appex"

    /// Whether the extension can read a file next to the previewed one without macOS asking the user for access, which
    /// would hold up the preview. It asks for the folders below and for other volumes.
    static func canRead(_ file: URL) -> Bool {
        guard let home = SessionStore.userHome?.resolvingSymlinksInPath() else { return false }
        let path = file.resolvingSymlinksInPath().pathComponents
        let guarded = ["Desktop", "Documents", "Downloads", "Library"].map { home.appending(path: $0) } + [URL(filePath: "/Volumes")]
        return !guarded.contains { path.starts(with: $0.pathComponents) }
    }

    static func run() -> Never { exit(extensionMain(CommandLine.argc, CommandLine.unsafeArgv)) }
}
