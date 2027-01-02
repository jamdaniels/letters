import Foundation

/// Keeps the line breaks of the source visible. Markdown itself joins the lines of a paragraph and ignores further empty
/// lines, but what is typed on lines of its own is meant to stay there.
struct MarkdownLineBreaks {
    private let lines: [Substring.UTF8View]

    init(_ source: String) {
        lines = source.utf8.split(separator: 0x0A, omittingEmptySubsequences: false)
    }

    func apply(to blocks: inout [MarkdownBlock]) {
        let wrapped = wrappedLines(in: blocks)
        var lastLine = 0
        for index in blocks.indices {
            if index > 0 { blocks[index].blankLinesBefore = blankLines(before: blocks[index], after: lastLine) }
            lastLine = max(lastLine, blocks[index].line)
            if blocks[index].kind == .paragraph { showBreaks(in: &blocks[index].spans, except: wrapped) }
        }
    }

    private func showBreaks(in spans: inout [MarkdownSpan], except wrapped: Set<Int>) {
        guard spans.contains(where: { $0.endedLine != nil }) else { return }
        let old = spans
        spans = old.indices.compactMap { index in
            var span = old[index]
            guard let line = span.endedLine, index > 0, index + 1 < old.count else { return span }
            let (last, next) = (old[index - 1], old[index + 1])
            // There is a break already, from a tag.
            if last.text.hasSuffix("\u{2028}") || next.text.hasPrefix("\u{2028}") { return nil }
            // Rows of badges have a line for each.
            if !wrapped.contains(line), last.image == nil || next.image == nil { span.text = "\u{2028}" }
            return span
        }
    }

    // MARK: - Wrapped text

    /// Lines that end only because the whole file is wrapped at some width, as in many README files. Their paragraphs would
    /// fall apart.
    private func wrappedLines(in blocks: [MarkdownBlock]) -> Set<Int> {
        let breaks = blocks.filter { $0.kind == .paragraph }.flatMap(\.spans).compactMap(\.endedLine).filter { lines.indices.contains($0) }
        guard breaks.count >= 3 else { return [] }
        let lengths = breaks.map { String(Substring(lines[$0 - 1])).count }
        // Not the longest: an address can't be wrapped.
        let width = lengths.sorted()[(breaks.count - 1) * 95 / 100]
        guard (60...140).contains(width) else { return [] }
        let full = zip(breaks, lengths).filter { line, length in
            let nextWord = Substring(lines[line].drop(while: Self.isSpaceOrQuote)).prefix { $0 != " " && $0 != "\t" }
            return (length + 1 + nextWord.count) * 10 > width * 9
        }
        return full.count * 4 >= breaks.count * 3 ? Set(full.map(\.0)) : []
    }

    // MARK: - Empty lines

    private func blankLines(before block: MarkdownBlock, after lastLine: Int) -> Int {
        var line = min(block.line - 1, lines.count)
        var count = 0
        while line > lastLine, lines[line - 1].allSatisfy(Self.isSpaceOrQuote) {
            count += 1
            line -= 1
        }
        return count
    }

    private static func isSpaceOrQuote(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == UInt8(ascii: ">") }
}
