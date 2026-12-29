import Foundation
import Network
import Synchronization
import Testing
import WebKit
@testable import Letters

/// A page must not run scripts, reach the network or read files outside its folder and the open one around it.
@MainActor
@Test(arguments: [(nil, "7,0,0,0,0,0"), ("open", "7,7,0,0,0,0"), ("other", "7,0,0,0,0,0")] as [(String?, String)])
func pagesAreCutOff(openFolder: String?, expected: String) async throws {
    let connections = Connections()
    let listener = try await connections.listen()
    defer { listener.cancel() }
    let web = "http://127.0.0.1:\(try #require(listener.port).rawValue)"

    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "open/sité 1", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="7" height="7"/>"#.utf8)
    try svg.write(to: folder.appending(path: "in side.svg"))
    try svg.write(to: root.appending(path: "open/beside.svg"))
    try svg.write(to: root.appending(path: "outside.svg"))
    try FileManager.default.createSymbolicLink(at: folder.appending(path: "link.svg"), withDestinationURL: root.appending(path: "outside.svg"))
    try Data("body { color: rgb(1, 2, 3) }".utf8).write(to: folder.appending(path: "style.css"))
    try Data("document.title = 'ran'".utf8).write(to: folder.appending(path: "script.js"))

    let page = HTMLPageView(openFolder: openFolder.map { root.appending(path: $0, directoryHint: .isDirectory) })
    page.frame = NSRect(x: 0, y: 0, width: 400, height: 400)
    page.show("""
    <!DOCTYPE html><title>é</title>
    <link rel="stylesheet" href="style.css"><script src="script.js"></script><script>document.title = 'ran'</script>
    <link rel="preconnect" href="\(web)"><link rel="stylesheet" href="\(web)/a.css"><link rel="preload" as="image" href="\(web)/p.png">
    <style>@font-face { font-family: F; src: url(\(web)/f.woff) } p { font-family: F; background: url(\(web)/b.png) }</style>
    <img src="in%20side.svg"><img src="../beside.svg"><img src="../../outside.svg"><img src="link.svg"><img src="file://\(root.path)/outside.svg">
    <img src="\(web)/i.png" onerror="document.title = 'ran'"><iframe src="\(web)/frame"></iframe><video src="\(web)/v.mp4" autoplay></video>
    <meta http-equiv="refresh" content="0; url=\(web)/refresh"><p>Text</p>
    """, of: folder.appending(path: "index.html"))

    let script = "document.readyState === 'complete' && document.images.length ? [...document.images].map(i => i.naturalWidth).join() : ''"
    var widths = ""
    for _ in 0..<100 where widths.isEmpty {
        try await Task.sleep(for: .milliseconds(100))
        widths = try await page.evaluateJavaScript(script) as? String ?? ""
    }
    try await Task.sleep(for: .seconds(1))
    #expect(widths == expected)
    #expect(try await page.evaluateJavaScript("document.title") as? String == "é")
    #expect(try await page.evaluateJavaScript("getComputedStyle(document.body).color") as? String == "rgb(1, 2, 3)")
    #expect(connections.count.withLock { $0 } == 0)
}

@MainActor
@Test func svgsAreImagesWithoutScripts() async throws {
    let page = HTMLPageView(openFolder: nil)
    page.frame = NSRect(x: 0, y: 0, width: 400, height: 400)
    page.show("""
    <svg xmlns="http://www.w3.org/2000/svg" width="30" height="20"><script>top.document.title = 'ran'</script></svg>
    """, of: URL(fileURLWithPath: "/tmp/a & b.svg"))
    var size = ""
    for _ in 0..<100 where size.isEmpty {
        try await Task.sleep(for: .milliseconds(100))
        size = try await page.evaluateJavaScript("[...document.images].filter(i => i.complete).map(i => i.naturalWidth + 'x' + i.naturalHeight).join()") as? String ?? ""
    }
    #expect(size == "30x20")
    #expect(try await page.evaluateJavaScript("document.title") as? String == "")
}

private final class Connections: Sendable {
    let count = Mutex(0)

    func listen() async throws -> NWListener {
        // Only on this Mac: a port open to the network can make macOS ask for permission.
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            self.count.withLock { $0 += 1 }
            connection.cancel()
        }
        let resumed = Mutex(false)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.withLock({ let was = $0; $0 = true; return !was }) { continuation.resume() }
                case .failed(let error):
                    if resumed.withLock({ let was = $0; $0 = true; return !was }) { continuation.resume(throwing: error) }
                case .cancelled:
                    if resumed.withLock({ let was = $0; $0 = true; return !was }) { continuation.resume(throwing: CancellationError()) }
                default: break
                }
            }
            listener.start(queue: .global())
        }
        return listener
    }
}
