import Foundation
import LettersCore

/// The Quick Look extension's connection to its service, which does what the sandbox of the extension doesn't allow.
@MainActor
enum PreviewService {
    private static let connection: NSXPCConnection? = Bundle.main.bundleIdentifier.map { extensionID in
        let connection = NSXPCConnection(serviceName: "\(extensionID).service")
        connection.remoteObjectInterface = NSXPCInterface(with: (any PreviewServing).self)
        connection.resume()
        return connection
    }

    static func open(_ url: URL) {
        (connection?.remoteObjectProxy as? any PreviewServing)?.open(url)
    }

    /// Nil if the source can't be drawn.
    static func draw(_ request: DiagramHelper.Request) async -> DiagramHelper.Drawing? {
        guard request.source.utf8.count <= DiagramHelper.maxLength, let connection, let input = try? PropertyListEncoder().encode(request) else { return nil }
        // Either the reply or the error handler is called, once.
        let output: Data? = await withCheckedContinuation { continuation in
            let service = connection.remoteObjectProxyWithErrorHandler { _ in continuation.resume(returning: nil) } as? any PreviewServing
            guard let service else { return continuation.resume(returning: nil) }
            service.draw(input) { continuation.resume(returning: $0) }
        }
        return output.flatMap { try? PropertyListDecoder().decode(DiagramHelper.Drawing.self, from: $0) }
    }
}
