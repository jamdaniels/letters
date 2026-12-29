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
        guard request.source.utf8.count <= DiagramHelper.maxLength, let input = try? PropertyListEncoder().encode(request) else { return nil }
        let output = await ask { $0.draw(input, reply: $1) }
        return output.flatMap { try? PropertyListDecoder().decode(DiagramHelper.Drawing.self, from: $0) }
    }

    /// Nil if the file isn't an image, or can't be drawn.
    static func drawPicture(_ file: Data, maxPixels: Int) async -> DiagramHelper.Picture? {
        let output = await ask { $0.drawPicture(file, maxPixels: maxPixels, reply: $1) }
        return await Task.detached { output.flatMap { try? PropertyListDecoder().decode(DiagramHelper.Picture.self, from: $0) } }.value
    }

    private static func ask(_ question: (any PreviewServing, @escaping @Sendable (Data?) -> Void) -> Void) async -> Data? {
        guard let connection else { return nil }
        // Either the reply or the error handler is called, once.
        return await withCheckedContinuation { continuation in
            guard let service = remoteProxy(on: connection, onError: { continuation.resume(returning: nil) }) else {
                return continuation.resume(returning: nil)
            }
            question(service) { continuation.resume(returning: $0) }
        }
    }

    // Outside @MainActor: NSXPCConnection calls the error handler on its own queue.
    private nonisolated static func remoteProxy(on connection: NSXPCConnection, onError: @escaping @Sendable () -> Void) -> (any PreviewServing)? {
        connection.remoteObjectProxyWithErrorHandler { _ in onError() } as? any PreviewServing
    }
}
