import Cocoa
import LettersCore

/// Loads the web images of Markdown files. They are kept in memory while there is room, and on disk for as long as their
/// server allows. Nothing is sent along: no cookies and no page they are on. A file can come from anyone, so
/// local and unencrypted addresses stay links, and images can't use much memory or time.
@MainActor
final class WebImages {
    static let shared = WebImages()

    enum State {
        case loading
        case loaded(NSImage)
        case failed
    }

    /// Larger files stay links.
    nonisolated static let maxBytes = 40_000_000
    /// How many are loaded at a time, and at most for one text; the rest stay links.
    static let maxLoads = 8
    static let maxCount = 300
    /// How long a failed image isn't tried again.
    var retryDelay: TimeInterval = 30

    var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = URLCache(memoryCapacity: 0, diskCapacity: 200_000_000, directory: URL.cachesDirectory.appending(path: "\(AppIdentity.name)/Images"))
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration)
    }()

    private struct Key: Hashable {
        var url: URL
        var maxPixels: Int
    }

    private let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 200_000_000
        return cache
    }()
    private var loading: [Key: Task<NSImage?, Never>] = [:]
    private var failures: [URL: Date] = [:]

    /// Where to load an image from, or nil for one that stays a link. Only encrypted connections are made: nearly every
    /// server has the image at the same address with encryption, and what runs on this Mac or its network rarely does.
    nonisolated static func address(of url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        if parts.scheme?.lowercased() == "http", parts.port == nil { parts.scheme = "https" }
        guard parts.scheme?.lowercased() == "https", let address = parts.url, let host = address.host(percentEncoded: false), !isLocal(host) else { return nil }
        return address
    }

    /// Names of this Mac and of devices nearby, and all numeric addresses, in any notation.
    private nonisolated static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        var number = in_addr()
        guard host.contains("."), !host.contains(":"), inet_aton(host, &number) == 0 else { return true }
        return [".localhost", ".local", ".internal", ".lan", ".home", ".home.arpa"].contains { host.hasSuffix($0) }
    }

    /// Without loading it.
    func state(of url: URL, maxPixels: Int = DiagramHelper.maxPixels) -> State {
        if let image = images.object(forKey: "\(maxPixels) \(url.absoluteString)" as NSString) { return .loaded(image) }
        if let failure = failures[url], -failure.timeIntervalSinceNow < retryDelay { return .failed }
        return .loading
    }

    /// Nil if it can't be loaded. Goes on if the caller is cancelled, because the image is likely needed again soon.
    func load(_ url: URL, maxPixels: Int = DiagramHelper.maxPixels) async -> NSImage? {
        let key = Key(url: url, maxPixels: maxPixels)
        if case .loaded(let image) = state(of: url, maxPixels: maxPixels) { return image }
        if let task = loading[key] { return await task.value }
        let task = Task {
            let image = await fetch(url, maxPixels: maxPixels)
            loading[key] = nil
            failures[url] = image == nil ? .now : nil
            if let image { images.setObject(image, forKey: "\(maxPixels) \(url.absoluteString)" as NSString, cost: image.memory) }
            return image
        }
        loading[key] = task
        return await task.value
    }

    private func fetch(_ url: URL, maxPixels: Int) async -> NSImage? {
        guard let address = Self.address(of: url), let data = await Self.download(address, with: session) else { return nil }
        return await Pictures.decode(data, maxPixels: maxPixels, anyFormat: false)
    }

    /// Stops as soon as the file is too large.
    private nonisolated static func download(_ url: URL, with session: URLSession) async -> Data? {
        guard let (bytes, response) = try? await session.bytes(from: url, delegate: Redirects()) else { return nil }
        guard (response as? HTTPURLResponse).map({ 200..<300 ~= $0.statusCode }) ?? true, response.expectedContentLength <= maxBytes else {
            bytes.task.cancel()
            return nil
        }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                guard data.count <= maxBytes else {
                    bytes.task.cancel()
                    return nil
                }
            }
        } catch { return nil }
        return data
    }

    /// Follows redirects only to where an image could be loaded from directly.
    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, let address = WebImages.address(of: url) else { return nil }
            var request = request
            request.url = address
            return request
        }
    }
}

extension MarkdownBlock {
    /// Addresses of the images in the block.
    var images: [URL] {
        var spans = spans
        if case .table(let table) = kind { spans += table.rows.joined().joined() }
        return spans.compactMap(\.image)
    }
}
