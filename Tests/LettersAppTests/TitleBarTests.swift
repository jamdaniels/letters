import Cocoa
import LettersCore
import Testing
@testable import Letters

@MainActor
struct TitleBarTests {
    /// The content lies below the title bar, and would take the double-click there.
    @Test(arguments: [false, true])
    func doubleClickBesideTheTabsZooms(showsSidebar: Bool) async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appending(path: "letters-title-bar-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = folder.appending(path: "session.json")
        let controller = MainWindowController(session: SessionStore.load(from: session), sessionURL: session, isMain: false)
        let window = try #require(controller.window)
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        if showsSidebar { controller.toggleFileSidebar(nil) }
        try await Task.sleep(for: .milliseconds(500))

        let frameView = try #require(window.contentView?.superview)
        let point = NSPoint(x: window.frame.width - 60, y: window.frame.height - 26)
        let hit = try #require(frameView.hitTest(frameView.convert(point, from: nil)) as? TitleBarMouseArea)
        let size = window.frame.size
        hit.mouseDown(with: try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 2, pressure: 1
        )))
        #expect(await eventually { window.frame.width > size.width && window.frame.height > size.height })
    }
}
