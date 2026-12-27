import Cocoa
import LettersCore

/// Loads the web images of Markdown files. They are kept in memory while there is room, and on disk for as long as their
/// server allows. Nothing is sent along: no cookies and no page they are on. A file can come from anyone, so its images
/// can't reach this Mac or its network, nor use much memory or time.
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
    private static let maxProcesses = 4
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
    private var processes = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// Where to load an image from, or nil for one that stays a link. Only encrypted connections are made: nearly every
    /// server has the image at the same address with encryption, and what runs on this Mac or its network rarely does.
    nonisolated static func address(of url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        if parts.scheme?.lowercased() == "http", parts.port == nil { parts.scheme = "https" }
        guard parts.scheme?.lowercased() == "https", let address = parts.url, let host = address.host(percentEncoded: false), !isLocal(host) else { return nil }
        return address
    }

    /// Whether the name leads to this Mac or its network, which names on the internet can do as well.
    nonisolated static func leadsNearby(_ host: String) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var list: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, nil, nil, &list) == 0 else { return continuation.resume(returning: false) }
                defer { freeaddrinfo(list) }
                let isNearby = sequence(first: list) { $0?.pointee.ai_next }.prefix { $0 != nil }.contains { entry in
                    guard let address = entry?.pointee.ai_addr else { return false }
                    switch Int32(address.pointee.sa_family) {
                    case AF_INET:
                        return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { isNearby(withUnsafeBytes(of: $0.pointee.sin_addr, Array.init)) }
                    case AF_INET6:
                        let bytes = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin6_addr, Array.init) }
                        if bytes.starts(with: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF]) { return isNearby(Array(bytes.suffix(4))) }
                        // Itself, unique local, link-local and multicast.
                        return bytes.prefix(15).allSatisfy { $0 == 0 } || bytes[0] & 0xFE == 0xFC || (bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80) || bytes[0] == 0xFF
                    default:
                        return false
                    }
                }
                continuation.resume(returning: isNearby)
            }
        }
    }

    private nonisolated static func isNearby(_ ip: [UInt8]) -> Bool {
        switch (ip[0], ip[1]) {
        case (0, _), (10, _), (127, _), (100, 64...127), (169, 254), (172, 16...31), (192, 168), (224..., _): true
        default: false
        }
    }

    /// Names of this Mac and of devices nearby, and all numeric addresses, in any notation.
    private nonisolated static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        var number = in_addr()
        guard host.contains("."), !host.contains(":"), inet_aton(host, &number) == 0 else { return true }
        return [".localhost", ".local", ".internal", ".lan", ".home", ".home.arpa"].contains { host.hasSuffix($0) }
    }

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
        guard let address = Self.address(of: url), await !Self.leadsNearby(address.host() ?? ""),
              let data = await Self.download(address, with: session) else { return nil }
        return await decode(data)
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
            guard let url = request.url, let address = WebImages.address(of: url), await !WebImages.leadsNearby(address.host() ?? "") else { return nil }
            var request = request
            request.url = address
            return request
        }
    }

    /// In the helper, a few at a time.
    private func decode(_ data: Data) async -> NSImage? {
        if processes == Self.maxProcesses { await withCheckedContinuation { waiting.append($0) } } else { processes += 1 }
        defer { if waiting.isEmpty { processes -= 1 } else { waiting.removeFirst().resume() } }
        guard let picture = await DiagramHelper.drawPicture(data, with: DiagramStore.shared.executable),
              1...100_000 ~= picture.width, 1...100_000 ~= picture.height else { return nil }
        let image = NSImage(size: NSSize(width: picture.width, height: picture.height))
        for bitmap in picture.bitmaps {
            let sizes = 1...DiagramHelper.maxPixels
            guard sizes ~= bitmap.width, sizes ~= bitmap.height, bitmap.pixels.count == bitmap.width * bitmap.height * 4,
                  let provider = CGDataProvider(data: bitmap.pixels as CFData), let space = CGColorSpace(name: CGColorSpace.displayP3),
                  let pixels = CGImage(
                      width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bitmap.width * 4, space: space,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                      decode: nil, shouldInterpolate: true, intent: .defaultIntent
                  ) else { return nil }
            let representation = NSBitmapImageRep(cgImage: pixels)
            representation.size = image.size
            image.addRepresentation(representation)
        }
        return image.representations.isEmpty ? nil : image
    }
}

extension MarkdownBlock {
    /// Addresses of the web images in the block that can be loaded.
    var webImages: [URL] {
        var spans = spans
        if case .table(let table) = kind { spans += table.rows.joined().joined() }
        return spans.compactMap(\.image).filter { WebImages.address(of: $0) != nil }
    }
}
