import Cocoa
import Testing
@testable import Letters

/// Answers instead of the network: "missing" with an error, and others with what `answers` has for their name.
private final class FakeWeb: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var image = Data()
    nonisolated(unsafe) static var answers: [String: Data] = [:]
    nonisolated(unsafe) static var redirects: [String: String] = [:]
    nonisolated(unsafe) static var requests: [URL] = []

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        Self.requests.append(url)
        let name = url.deletingPathExtension().lastPathComponent
        if let target = Self.redirects[name].flatMap(URL.init) {
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: url.path.contains("missing") ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.answers[name] ?? Self.image)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
@Suite(.serialized)
struct WebImageTests {
    private let view = MarkdownTextView()
    private let scrollView = EditorScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: .borderless, backing: .buffered, defer: true)

    init() throws {
        _ = NSApplication.shared
        FakeWeb.image = try png(width: 300, height: 200)
        (FakeWeb.answers, FakeWeb.redirects, FakeWeb.requests) = ([:], [:], [])
        DiagramStore.shared.executable = Bundle(for: FakeWeb.self).bundleURL.deletingLastPathComponent().appending(path: "LettersDiagrams")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeWeb.self]
        WebImages.shared.session = URLSession(configuration: configuration)
        window.contentView = scrollView
        view.setFrameSize(scrollView.contentSize)
        scrollView.documentView = view
        view.setFrameOrigin(.zero)
    }

    /// Another address each time, because images stay in memory.
    private func address(_ name: String) -> String { "https://example.test/\(UUID().uuidString)/\(name).png" }
    private func show(_ text: String) { view.show(text, folder: nil, font: .systemFont(ofSize: 15)) }
    private func attachments() -> [NSTextAttachmentCell] {
        var cells: [NSTextAttachmentCell] = []
        view.textStorage?.enumerateAttribute(.attachment, in: view.textStorage!.fullRange) { value, _, _ in
            if let cell = (value as? NSTextAttachment)?.attachmentCell as? NSTextAttachmentCell { cells.append(cell) }
        }
        return cells
    }

    private func load(_ name: String) async -> NSImage? { await WebImages.shared.load(URL(string: address(name))!) }

    @Test func onlyEncryptedAddressesOnTheInternetAreLoaded() async {
        for local in [
            "https://localhost/a.png", "https://LOCALHOST./a.png", "https://a.localhost/a.png", "https://127.0.0.1/a.png", "https://127.1/a.png",
            "https://2130706433/a.png", "https://0x7f.0.0.1/a.png", "https://192.168.1.1/a.png", "https://[::1]/a.png", "https://[::ffff:127.0.0.1]/a.png",
            "https://router/a.png", "https://printer.local/a.png", "https://%6cocalhost/a.png", "https://127\u{3002}0\u{3002}0\u{3002}1/a.png",
            "http://localhost:8080/a.png", "http://example.test:8080/a.png", "ftp://example.test/a.png",
        ] {
            guard let url = URL(string: local) else { continue }
            #expect(WebImages.address(of: url) == nil, "\(local)")
            #expect(await WebImages.shared.load(url) == nil)
        }
        #expect(FakeWeb.requests.isEmpty)
        #expect(WebImages.address(of: URL(string: "http://example.test/a.png?b=1")!)?.absoluteString == "https://example.test/a.png?b=1")
        show("![Local](http://localhost:8080/a.png)")
        #expect(view.string == "Local" && attachments().isEmpty)
    }

    @Test func redirectsStayOnTheInternet() async {
        FakeWeb.redirects = ["moved": address("new"), "local": "https://127.0.0.1/x.png", "plain": "http://localhost:8080/x.png"]
        #expect(await load("moved") != nil)
        #expect(await load("local") == nil)
        #expect(await load("plain") == nil)
        #expect(FakeWeb.requests.allSatisfy { $0.host() == "example.test" })
    }

    @Test func webSVGsAreDrawnInTimeOrStayLinks() async {
        func svg(_ content: String) -> Data {
            Data("<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"90\" height=\"20\">\(content)</svg>".utf8)
        }
        // Ten copies of ten copies, nine times over.
        let copies = (1...9).map { level in "<g id=\"a\(level)\">" + String(repeating: "<use xlink:href=\"#a\(level - 1)\"/>", count: 10) + "</g>" }.joined()
        FakeWeb.answers = [
            "badge": svg("<rect width=\"90\" height=\"20\" fill=\"#ff0000\"/>"),
            "endless": svg("<defs><g id=\"a0\"><rect width=\"5\" height=\"5\"/></g>\(copies)</defs><use xlink:href=\"#a9\"/>"),
        ]
        let badge = await load("badge")
        #expect(badge?.size == NSSize(width: 90, height: 20))
        #expect(badge?.representations.map(\.pixelsWide) == [180, 1600])
        let color = badge?.representations.first.flatMap { $0.cgImage(forProposedRect: nil, context: nil, hints: nil) }.flatMap { NSBitmapImageRep(cgImage: $0).colorAt(x: 90, y: 20) }
        #expect((color?.redComponent ?? 0) > 0.8 && (color?.blueComponent ?? 1) < 0.3)
        let start = ContinuousClock.now
        #expect(await load("endless") == nil)
        #expect(ContinuousClock.now - start < .seconds(8))
    }

    @Test func rareFormatsStayLinks() async throws {
        let tiff = try #require(NSBitmapImageRep(data: png(width: 30, height: 20))?.tiffRepresentation)
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 30, height: 20))
        let pdf = view.dataWithPDF(inside: view.bounds)
        FakeWeb.answers = ["tiff": tiff, "pdf": pdf, "disguised": pdf + Data("\n%<svg".utf8)]
        #expect(await load("tiff") == nil)
        #expect(await load("pdf") == nil)
        #expect(await load("disguised") == nil)
    }

    @Test func onlySomeImagesLoadPerText() async {
        show((0..<(WebImages.maxCount + 20)).map { "![](\(address("missing\($0)")))" }.joined(separator: "\n\n"))
        #expect(await eventually { FakeWeb.requests.count >= WebImages.maxCount })
        try? await Task.sleep(for: .milliseconds(500))
        #expect(FakeWeb.requests.count == WebImages.maxCount)
    }

    @Test func hugeImagesStayLinks() async throws {
        // What follows an image in its file is ignored.
        let image = try png(width: 30, height: 20)
        FakeWeb.answers = [
            "longer": image + Data(count: 1000), "large": image + Data(count: WebImages.maxBytes), "pixels": try png(width: 20_000, height: 6000),
        ]
        #expect(await load("longer") != nil)
        #expect(await load("large") == nil)
        #expect(await load("pixels") == nil)
    }
}
