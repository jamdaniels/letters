import Cocoa
import Testing
@testable import Letters

/// Diagrams are drawn by the app's own executable, which the tests are built next to.
@MainActor
@Suite(.serialized)
struct DiagramTests {
    private final class Marker {}
    private let executable = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "letters")

    init() {
        _ = NSApplication.shared
        DiagramStore.shared.executable = executable
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<250 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    @Test func onlyRealDiagramsAreDrawn() async {
        #expect(await DiagramHelper.draw("flowchart LR\nA --> B", with: executable) != nil)
        #expect(await DiagramHelper.draw("no diagram", with: executable) == nil)
        // Crashes MermaidKit 2.13.0.
        #expect(await DiagramHelper.draw("kanban\n  a[A]\n    b[B } ]@{ ticket: X", with: executable) == nil)
        #expect(await DiagramHelper.draw(String(repeating: "x", count: 40_000), with: URL(filePath: "/usr/bin/true")) == nil, "writing to an ended helper")
    }

    @Test func diagramsFollowTheText() async {
        let view = MarkdownTextView()
        func show(_ diagram: String) { view.show("Text\n\n```mermaid\n\(diagram)\n```", folder: nil, font: .systemFont(ofSize: 15)) }
        func cell() -> DiagramCell? {
            guard let storage = view.textStorage, storage.length > 5 else { return nil }
            return (storage.attribute(.attachment, at: 5, effectiveRange: nil) as? NSTextAttachment)?.attachmentCell as? DiagramCell
        }
        show("flowchart LR\nA --> B")
        #expect(await eventually { cell() != nil })
        let width = cell()?.cellSize().width ?? 0
        show("flowchart LR\nA --> B --> C")
        #expect(cell() != nil, "the old one stays until the new one is drawn")
        #expect(await eventually { (cell()?.cellSize().width ?? 0) > width })
        show("flowchart LR\nA --")
        show("no diagram")
        #expect(await eventually { view.string == "Text\nno diagram" })
    }
}
