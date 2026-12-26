import Cocoa
import Testing
@testable import Letters

/// Answers instead of the network: "slow" after half a second, "missing" with an error, "page" with a web page.
private final class FakeWeb: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var isOffline = false
    nonisolated(unsafe) static var image = Data()

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, !Self.isOffline else { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
        if url.path.contains("slow") { Thread.sleep(forTimeInterval: 0.5) }
        let response = HTTPURLResponse(url: url, statusCode: url.path.contains("missing") ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: url.path.contains("page") ? Data("<html></html>".utf8) : Self.image)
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
        FakeWeb.isOffline = false
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeWeb.self]
        WebImages.shared.session = URLSession(configuration: configuration)
        WebImages.shared.retryDelay = 30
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

    @Test func imagesReplaceTheirLinks() async {
        show("Before\n\n![Photo](\(address("slow")))\n\n| A |\n|---|\n| ![Cell](\(address("b"))) |")
        #expect(view.string.contains("Photo"), "the text doesn't wait")
        #expect(await eventually { attachments().count == 2 })
        #expect(attachments().allSatisfy { $0.image?.size == NSSize(width: 300, height: 200) })
        #expect(!view.string.contains("Photo"))
    }

    @Test func missingAndOfflineImagesStayLinksUntilTheyLoad() async {
        let photo = address("photo")
        let text = "![Gone](\(address("missing"))) ![Page](\(address("page"))) ![Photo](\(photo))"
        FakeWeb.isOffline = true
        show(text)
        func isFailed() -> Bool { if case .failed = WebImages.shared.state(of: URL(string: photo)!) { true } else { false } }
        #expect(await eventually { isFailed() })
        try? await Task.sleep(for: .milliseconds(400))
        #expect(view.string == "Gone Page Photo")
        #expect(view.textStorage?.attribute(.link, at: 11, effectiveRange: nil) as? URL == URL(string: photo))

        FakeWeb.isOffline = false
        WebImages.shared.retryDelay = 0
        show(text)
        #expect(await eventually { attachments().count == 1 })
        #expect(view.string.hasPrefix("Gone Page "))
    }

    @Test func theTextOnScreenStaysInPlace() async {
        let paragraphs = (1...100).map { "Paragraph \($0)." }.joined(separator: "\n\n")
        show("![Above](\(address("slow")))\n\n\(paragraphs)")
        scrollView.scrollOffset = 1000
        func top() -> CGFloat {
            let range = (view.string as NSString).range(of: "Paragraph 40.")
            let glyph = view.layoutManager!.glyphIndexForCharacter(at: range.location)
            return view.layoutManager!.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY - scrollView.scrollOffset
        }
        let before = top()
        #expect(await eventually { attachments().count == 1 })
        #expect(abs(top() - before) < 1)
        #expect(scrollView.scrollOffset > 1100)
    }

    @Test func imagesWithAKnownSizeKeepTheirPlaceFree() async {
        show("<img src=\"\(address("slow"))\" width=\"150\" height=\"100\">\n\nText")
        let height = view.frame.height
        #expect(attachments().count == 1 && attachments()[0].image == nil)
        #expect(await eventually { attachments().first?.image != nil })
        #expect(view.frame.height == height)
    }
}
