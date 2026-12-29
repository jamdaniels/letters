import Cocoa
import LettersCore
import Testing
@testable import Letters

/// Diagrams are drawn by a program of their own, which the tests are built next to.
@MainActor
@Suite(.serialized)
struct DiagramTests {
    private final class Marker {}
    private let executable = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "LettersDiagrams")

    init() {
        _ = NSApplication.shared
        DiagramStore.shared.executable = executable
    }

    @Test func onlyRealDiagramsAreDrawn() async {
        #expect(await DiagramHelper.draw(DiagramHelper.request(for: "flowchart LR\nA --> B"), with: executable) != nil)
        #expect(await DiagramHelper.draw(DiagramHelper.request(for: "no diagram"), with: executable) == nil)
        // Crashes MermaidKit 2.13.0.
        #expect(await DiagramHelper.draw(DiagramHelper.request(for: "kanban\n  a[A]\n    b[B } ]@{ ticket: X"), with: executable) == nil)
        #expect(await DiagramHelper.draw(DiagramHelper.request(for: String(repeating: "x", count: 40_000)), with: URL(filePath: "/usr/bin/true")) == nil, "writing to an ended helper")
    }
}
