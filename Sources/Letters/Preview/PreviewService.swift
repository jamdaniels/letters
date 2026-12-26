import Cocoa

@objc private protocol PreviewServing {
    /// Replies with an encoded `DiagramHelper.Drawing`, or nil.
    func draw(_ source: String, reply: @escaping @Sendable (Data?) -> Void)
    func open(_ url: URL)
}

/// Does for the Quick Look extension what its sandbox doesn't allow: starting `DiagramHelper` and opening links.
enum PreviewService {
    // MARK: - In the service

    static func run() -> Never {
        let listener = NSXPCListener.service()
        let delegate = Listener()
        listener.delegate = delegate
        withExtendedLifetime(delegate) { listener.resume() }
        exit(0)
    }

    private final class Listener: NSObject, NSXPCListenerDelegate, PreviewServing {
        func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
            connection.exportedInterface = NSXPCInterface(with: (any PreviewServing).self)
            connection.exportedObject = self
            connection.resume()
            return true
        }

        func draw(_ source: String, reply: @escaping @Sendable (Data?) -> Void) {
            guard let executable = Bundle.main.executableURL else { return reply(nil) }
            Task { reply(await DiagramHelper.draw(source, with: executable).flatMap { try? PropertyListEncoder().encode($0) }) }
        }

        func open(_ url: URL) {
            Task { @MainActor in
                guard url.isFileURL else { return MarkdownLink.openExternal(url) }
                // In the app around the extension, never in one that could run the file.
                let folders = sequence(first: Bundle.main.bundleURL) { $0.pathComponents.count > 1 ? $0.deletingLastPathComponent() : nil }
                guard let app = folders.first(where: { $0.pathExtension == "app" }) else { return }
                _ = try? await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }

    // MARK: - In the extension

    private static func connect() -> NSXPCConnection? {
        guard let extensionID = Bundle.main.bundleIdentifier else { return nil }
        let connection = NSXPCConnection(serviceName: "\(extensionID).service")
        connection.remoteObjectInterface = NSXPCInterface(with: (any PreviewServing).self)
        connection.resume()
        return connection
    }

    @MainActor private static let linkConnection = connect()

    /// Opens a web or mail link in its app, and a file in Letters.
    @MainActor static func open(_ url: URL) {
        (linkConnection?.remoteObjectProxy as? any PreviewServing)?.open(url)
    }

    /// Nil if the source can't be drawn.
    static func draw(_ source: String) async -> DiagramHelper.Drawing? {
        guard source.utf8.count <= DiagramHelper.maxLength, let connection = connect() else { return nil }
        defer { connection.invalidate() }
        // Either the reply or the error handler is called, once.
        let data: Data? = await withCheckedContinuation { continuation in
            let service = connection.remoteObjectProxyWithErrorHandler { _ in continuation.resume(returning: nil) } as? any PreviewServing
            guard let service else { return continuation.resume(returning: nil) }
            service.draw(source) { continuation.resume(returning: $0) }
        }
        return data.flatMap { try? PropertyListDecoder().decode(DiagramHelper.Drawing.self, from: $0) }
    }
}
