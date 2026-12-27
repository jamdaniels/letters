import AppKit
import Testing
@testable import Letters

/// Table columns fit the width of the text, also while a window changes its size.
@MainActor
struct TableTests {
    private let view = MarkdownTextView()
    private let scrollView = EditorScrollView(frame: NSRect(x: 0, y: 0, width: 1000, height: 400))
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 400), styleMask: .borderless, backing: .buffered, defer: true)
    private static let long = String(repeating: "some longer text ", count: 12)

    private func show(_ markdown: String, width: CGFloat) {
        window.contentView = scrollView
        scrollView.documentView = view
        view.maxColumnWidth = 700
        view.show(markdown, folder: nil, font: .systemFont(ofSize: 15))
        resize(to: width)
    }

    private func resize(to width: CGFloat) {
        view.setFrameSize(NSSize(width: width, height: view.frame.height))
        view.layOutFullText()
    }

    /// How many lines a cell takes.
    private func lines(of text: String) throws -> Int {
        let layout = try #require(view.layoutManager)
        let range = (view.string as NSString).range(of: text)
        try #require(range.location != NSNotFound)
        var count = 0
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { _, _, _, _, _ in count += 1 }
        return count
    }

    /// The right edge of the text's table cells.
    private func rightEdge() throws -> CGFloat {
        let (layout, storage) = (try #require(view.layoutManager), try #require(view.textStorage))
        var edge: CGFloat = 0
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let cell = (value as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock else { return }
            edge = max(edge, layout.boundsRect(for: cell, at: layout.glyphIndexForCharacter(at: range.location), effectiveRange: nil).maxX)
        }
        return edge
    }

    @Test(arguments: ["", "- item\n\n  ", "> "])
    func shortCellsStayOnOneLine(prefix: String) throws {
        let rows = ["| Plant | Height | Width | Notes |", "|---|---|---|---|", "| Fern | 18 cm | 24 cm | \(Self.long)|"]
        let table = rows.enumerated().map { ($0.offset == 0 || prefix == "> " ? prefix : prefix.isEmpty ? "" : "  ") + $0.element }.joined(separator: "\n")
        show(table, width: 1000)
        // Rendered once, then only laid out again.
        for width in [1000, 700, 560, 460, 1000, 460] as [CGFloat] {
            resize(to: width)
            #expect(try lines(of: "18 cm") == 1 && lines(of: "24 cm") == 1, "\(prefix) \(width)")
            #expect(try rightEdge() <= view.textContainer!.size.width + 1, "\(prefix) \(width)")
        }
    }

    @Test func tablesThatFitAreNotWrapped() throws {
        show("| Name | Size of the plant |\n|---|---|\n| A short name | 18 cm at the top |", width: 1000)
        for width in [1000, 460, 400] as [CGFloat] {
            resize(to: width)
            for text in ["Size of the plant", "A short name", "18 cm at the top"] { #expect(try lines(of: text) == 1, "\(text) \(width)") }
        }
    }

    /// AppKit lays out what is on screen first, and can start in the middle of a table.
    @Test func spaceBelowTablesStaysWhenResizing() async throws {
        let table = "| Plant | Height | Notes |\n|---|---|---|\n" + (0..<3).map { "| Fern \($0) | 18 cm | \(Self.long)|\n" }.joined()
        show((1...20).map { "Paragraph \($0). \(Self.long)\n\n\(table)\n" }.joined(), width: 900)
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let layout = try #require(view.layoutManager)
        func spaces() -> [CGFloat] {
            (2...20).map { number in
                let glyph = layout.glyphIndexForCharacter(at: (view.string as NSString).range(of: "Paragraph \(number). ").location)
                return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY - layout.lineFragmentUsedRect(forGlyphAt: glyph - 2, effectiveRange: nil).maxY
            }
        }
        #expect(spaces().allSatisfy { $0 > 20 })
        view.scroll(toLine: 40)
        for width in Array(stride(from: 890, through: 500, by: -10)) + Array(stride(from: 500, through: 900, by: 10)) {
            window.setContentSize(NSSize(width: width, height: 400))
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
        let line = view.firstVisibleLine
        #expect(await eventually { spaces().allSatisfy { $0 > 20 } })
        #expect(view.firstVisibleLine == line)
    }
}
