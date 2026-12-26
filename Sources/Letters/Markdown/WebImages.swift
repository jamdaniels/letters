import Cocoa
import ImageIO
import LettersCore

/// Loads the web images of Markdown files. They are kept in memory while there is room, and on disk for as long as their
/// server allows. Nothing is sent along: no cookies and no page they are on.
@MainActor
final class WebImages {
    static let shared = WebImages()

    enum State {
        case loading
        case loaded(NSImage)
        case failed
    }

    /// Larger files stay links.
    private nonisolated static let maxBytes = 40_000_000
    /// Larger bitmaps are scaled down; no text column is that wide.
    private nonisolated static let maxPixels = 3000
    /// How long a failed image isn't tried again.
    var retryDelay: TimeInterval = 30

    var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = URLCache(memoryCapacity: 0, diskCapacity: 200_000_000, directory: URL.cachesDirectory.appending(path: "Letters/Images"))
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration)
    }()

    private let images: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.totalCostLimit = 200_000_000
        return cache
    }()
    private var loading: [URL: Task<NSImage?, Never>] = [:]
    private var failures: [URL: Date] = [:]

    nonisolated static func isWebImage(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased()) }

    /// Without loading it.
    func state(of url: URL) -> State {
        if let image = images.object(forKey: url as NSURL) { return .loaded(image) }
        if let failure = failures[url], -failure.timeIntervalSinceNow < retryDelay { return .failed }
        return .loading
    }

    /// Nil if it can't be loaded. Goes on if the caller is cancelled, because the image is likely needed again soon.
    func load(_ url: URL) async -> NSImage? {
        if case .loaded(let image) = state(of: url) { return image }
        if let task = loading[url] { return await task.value }
        let task = Task {
            let image = await fetch(url)
            loading[url] = nil
            failures[url] = image == nil ? .now : nil
            if let image { images.setObject(image, forKey: url as NSURL, cost: image.representations.map { $0.pixelsWide * $0.pixelsHigh * 4 }.max() ?? 0) }
            return image
        }
        loading[url] = task
        return await task.value
    }

    private func fetch(_ url: URL) async -> NSImage? {
        // macOS blocks unencrypted connections, and nearly every server has the image at the same address with encryption.
        var address = URLComponents(url: url, resolvingAgainstBaseURL: true)
        if address?.scheme?.lowercased() == "http", address?.port == nil { address?.scheme = "https" }
        guard let (data, response) = try? await session.data(from: address?.url ?? url),
              (response as? HTTPURLResponse).map({ 200..<300 ~= $0.statusCode }) ?? true, data.count <= Self.maxBytes else { return nil }
        return await Task.detached(priority: .userInitiated) { Self.decode(data) }.value?.image
    }

    private struct Decoded: @unchecked Sendable { let image: NSImage }

    /// Bitmaps are decoded right here, so that drawing them doesn't hold up scrolling.
    private nonisolated static func decode(_ data: Data) -> Decoded? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return Decoded(image: image) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return Decoded(image: NSImage(cgImage: bitmap, size: image.size))
    }
}

extension MarkdownBlock {
    /// Addresses of the web images in the block.
    var webImages: [URL] {
        var spans = spans
        if case .table(let table) = kind { spans += table.rows.joined().joined() }
        return spans.compactMap(\.image).filter(WebImages.isWebImage)
    }
}
