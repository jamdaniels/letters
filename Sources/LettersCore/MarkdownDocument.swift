import Foundation

/// A stretch of text with one style.
public struct MarkdownSpan: Equatable, Sendable {
    public struct Style: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let bold = Style(rawValue: 1)
        public static let italic = Style(rawValue: 2)
        public static let code = Style(rawValue: 4)
        public static let strikethrough = Style(rawValue: 8)
        public static let superscript = Style(rawValue: 16)
        public static let `subscript` = Style(rawValue: 32)
    }

    /// Size of an image: points, or a share of the text's width.
    public enum Length: Equatable, Sendable {
        case points(Double)
        case fraction(Double)

        /// No image is meant to be larger, and AppKit crashes on sizes that aren't finite.
        private static let maxPoints = 10_000.0

        init?(_ html: String) {
            guard let match = html.prefixMatch(of: /\s*(\d+(?:\.\d+)?)\s*(%|px)?/), let value = Double(match.1), value > 0 else { return nil }
            self = match.2 == "%" ? .fraction(min(value / 100, 1)) : .points(min(value, Self.maxPoints))
        }
    }

    /// A line break within a block.
    static let lineBreak = "\u{2028}"

    public var text: String
    public var style: Style = []
    public var link: URL?
    /// The span is an image; `text` is its description.
    public var image: URL?
    public var imageWidth: Length?
    public var imageHeight: Length?
    /// The span is a formula; `text` is its source.
    public var math: MarkdownMath?
}

public struct MarkdownTable: Equatable, Sendable {
    public var alignments: [MarkdownBlock.Alignment]
    /// The first row is the header, empty if there is none. Every row has a cell per column.
    public var rows: [[[MarkdownSpan]]]
}

public struct MarkdownBlock: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case paragraph
        case heading(level: Int)
        case code(language: String?)
        /// A formula on its own, in a single span.
        case math
        case table(MarkdownTable)
        case rule
        /// YAML front matter at the top of the file.
        case metadata
    }

    public enum Marker: Equatable, Sendable {
        case bullet
        case number(Int)
        case task(done: Bool)
    }

    public enum Container: Equatable, Sendable {
        case quote(id: Int)
        case item(id: Int, marker: Marker)
    }

    public enum Alignment: Sendable { case left, center, right }

    public var kind: Kind
    /// Quotes and list items around the block, from the outside in.
    public var containers: [Container]
    public var spans: [MarkdownSpan]
    /// Line in the source, from 1.
    public var line: Int
    public var alignment = Alignment.left
    /// The line above it in the source is empty.
    public var followsEmptyLine = false
}

/// Blocks of a Markdown text (GitHub flavored), parsed by Foundation. Safe to call off the main thread.
public enum MarkdownDocument {
    public static func isMarkdown(fileName: String) -> Bool {
        ["md", "markdown", "mdown", "mkd", "mdx"].contains((fileName as NSString).pathExtension.lowercased())
    }

    public static func parse(_ source: String) -> [MarkdownBlock] {
        let source = source.utf8.contains(0x0D) ? source.replacing("\r\n", with: "\n") : source
        let (metadata, markdown, skippedLines) = splitFrontMatter(source)
        let math = MarkdownMathReader(markdown, startingLine: skippedLines + 1)
        var blocks = math.restore(blocks(of: math.text, metadata: metadata, skippedLines: skippedLines))
        let lines = source.utf8.split(separator: 0x0A, omittingEmptySubsequences: false)
        // Many blocks can be on one line, so the line above is read only once.
        var above: (index: Int, isEmpty: Bool)?
        for index in blocks.indices where lines.indices.contains(blocks[index].line - 2) {
            let line = blocks[index].line - 2
            if above?.index != line { above = (line, lines[line].allSatisfy { " \t>".utf8.contains($0) }) }
            blocks[index].followsEmptyLine = above?.isEmpty == true
        }
        return blocks
    }

    private static func blocks(of body: String, metadata: String?, skippedLines: Int) -> [MarkdownBlock] {
        var reader = MarkdownHTMLReader()
        if let metadata {
            reader.add(MarkdownBlock(kind: .metadata, containers: [], spans: [MarkdownSpan(text: metadata)], line: 1))
        }
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible,
            appliesSourcePositionAttributes: true
        )
        guard let text = try? AttributedString(markdown: body, options: options) else {
            reader.add(MarkdownBlock(kind: .paragraph, containers: [], spans: [MarkdownSpan(text: body)], line: skippedLines + 1))
            return reader.finish()
        }
        let lines = LinkedImages(body)

        var table: (id: Int, block: MarkdownBlock)?
        var lastItem: MarkdownBlock.Container?
        for (intent, range) in text.runs[\.presentationIntent] {
            let components = intent?.components ?? []
            let content = text[range]
            let line = (content.runs.first?.markdownSourcePosition?.startLine ?? 1) + skippedLines
            let (containers, leaf) = split(components)

            let tableIntent = components.first { if case .table = $0.kind { true } else { false } }
            if let finished = table, finished.id != tableIntent?.identity {
                reader.add(finished.block)
                table = nil
            }
            if let tableIntent, case .table(let columns) = tableIntent.kind {
                if table == nil {
                    let alignments = columns.map { column -> MarkdownBlock.Alignment in
                        switch column.alignment {
                        case .center: .center
                        case .right: .right
                        default: .left
                        }
                    }
                    table = (tableIntent.identity, MarkdownBlock(kind: .table(MarkdownTable(alignments: alignments, rows: [])), containers: containers, spans: [], line: line))
                }
                add(spans(of: content, lines: lines, reader: &reader), at: components, toTableIn: &table!.block)
                continue
            }
            if content.runs.first?.inlinePresentationIntent?.contains(.blockHTML) == true {
                // Blocks of HTML that follow each other are one stretch of text, but each has its own run.
                for run in content.runs {
                    let line = (run.markdownSourcePosition?.startLine ?? 1) + skippedLines
                    reader.read(String(content[run.range].characters), in: containers, line: line)
                }
                continue
            }

            var block = MarkdownBlock(kind: .paragraph, containers: containers, spans: [], line: line)
            switch leaf {
            case .header(let level):
                block.kind = .heading(level: level)
                block.spans = spans(of: content, lines: lines, reader: &reader)
            case .codeBlock(let language):
                var code = String(content.characters)
                if code.hasSuffix("\n") { code.removeLast() }
                block.kind = .code(language: language?.split(whereSeparator: { " ,{".contains($0) }).first.map(String.init))
                block.spans = [MarkdownSpan(text: code)]
            case .thematicBreak:
                block.kind = .rule
            default:
                block.spans = spans(of: content, lines: lines, reader: &reader)
                readTaskMarker(&block, isFirstInItem: block.containers.last != lastItem)
                if let title = readAlertTitle(&block) { reader.add(title) }
            }
            lastItem = block.containers.last
            if block.kind == .paragraph, block.spans.allSatisfy({ $0.image == nil && $0.text.allSatisfy(\.isWhitespace) }) { continue }
            reader.add(block)
        }
        if let table { reader.add(table.block) }
        return reader.finish()
    }

    /// The containers from the outside in, and what the block itself is.
    private static func split(_ components: [PresentationIntent.IntentType]) -> ([MarkdownBlock.Container], PresentationIntent.Kind?) {
        var containers: [MarkdownBlock.Container] = []
        var leaf: PresentationIntent.Kind?
        var isOrdered: Bool?
        for component in components.reversed() {
            switch component.kind {
            case .blockQuote: containers.append(.quote(id: component.identity))
            case .orderedList: isOrdered = true
            case .unorderedList: isOrdered = false
            case .listItem(let ordinal):
                guard let isOrdered else { continue }
                containers.append(.item(id: component.identity, marker: isOrdered ? .number(ordinal) : .bullet))
            default: leaf = component.kind
            }
        }
        return (containers, leaf)
    }

    /// Foundation leaves out empty cells, so they are placed by their column.
    private static func add(_ spans: [MarkdownSpan], at components: [PresentationIntent.IntentType], toTableIn block: inout MarkdownBlock) {
        guard case .table(var table) = block.kind else { return }
        var (row, column) = (0, 0)
        for component in components {
            switch component.kind {
            case .tableRow(let index): row = index
            case .tableCell(let index): column = index
            default: break
            }
        }
        while table.rows.count <= row { table.rows.append(Array(repeating: [], count: table.alignments.count)) }
        guard column < table.alignments.count else { return }
        table.rows[row][column] = spans
        block.kind = .table(table)
    }

    private static func spans(of content: AttributedSubstring, lines: LinkedImages, reader: inout MarkdownHTMLReader) -> [MarkdownSpan] {
        defer { reader.endInline() }
        var spans: [MarkdownSpan] = []
        for run in content.runs {
            let intent = run.inlinePresentationIntent ?? []
            let text = String(content[run.range].characters)
            if intent.contains(.inlineHTML) {
                if let span = reader.inlineTag(text) { spans.append(span) }
                continue
            }
            let isBreak = !intent.isDisjoint(with: [.lineBreak, .softBreak])
            // The source often goes on in a new line after "<br>".
            if isBreak, spans.last?.text == MarkdownSpan.lineBreak { continue }
            var span = MarkdownSpan(text: isBreak ? MarkdownSpan.lineBreak : text, link: run.link, image: run.imageURL)
            if span.link != nil, span.image == nil, let position = run.markdownSourcePosition { span.image = lines.image(at: position) }
            if intent.contains(.stronglyEmphasized) { span.style.insert(.bold) }
            if intent.contains(.emphasized) { span.style.insert(.italic) }
            if intent.contains(.code) { span.style.insert(.code) }
            if intent.contains(.strikethrough) { span.style.insert(.strikethrough) }
            spans.append(reader.styled(span))
        }
        return spans
    }

    /// Foundation reports an image inside a link only as the link, so its address is read from the source.
    private struct LinkedImages {
        private let lines: [Substring.UTF8View]

        init(_ source: String) {
            lines = source.contains("[![") ? source.utf8.split(separator: 0x0A, omittingEmptySubsequences: false) : []
        }

        func image(at position: AttributeScopes.FoundationAttributes.MarkdownSourcePositionAttribute.Value) -> URL? {
            guard lines.indices.contains(position.startLine - 1) else { return nil }
            let rest = Substring(lines[position.startLine - 1].dropFirst(position.startColumn - 1))
            guard let match = rest.prefixMatch(of: /!\[[^\]]*\]\(\s*<?([^\s)>]+)/) else { return nil }
            return URL(string: String(match.1))
        }
    }

    /// GitHub's "[!NOTE]" at the start of a quote, as a title of its own.
    private static func readAlertTitle(_ block: inout MarkdownBlock) -> MarkdownBlock? {
        guard case .quote? = block.containers.last, let first = block.spans.first,
              let match = first.text.wholeMatch(of: /\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*/) else { return nil }
        var title = block
        title.spans = [MarkdownSpan(text: match.1.capitalized, style: .bold)]
        block.spans.removeFirst()
        if block.spans.first?.text.allSatisfy(\.isWhitespace) == true { block.spans.removeFirst() }
        return title
    }

    /// Foundation doesn't know task lists: "[ ] " or "[x] " at the start of a list item.
    private static func readTaskMarker(_ block: inout MarkdownBlock, isFirstInItem: Bool) {
        guard isFirstInItem, case .item(let id, .bullet)? = block.containers.last, let first = block.spans.first, first.style.isEmpty,
              let match = first.text.prefixMatch(of: /\[([ xX])\]\s+/) else { return }
        block.spans[0].text.removeSubrange(match.range)
        block.containers[block.containers.count - 1] = .item(id: id, marker: .task(done: match.1 != " "))
    }

    private static func splitFrontMatter(_ source: String) -> (metadata: String?, body: String, skippedLines: Int) {
        guard source.hasPrefix("---\n") else { return (nil, source, 0) }
        let content = source.dropFirst(4)
        guard let end = content.firstRange(of: /(?m)^(?:---|\.\.\.)[ \t]*$/) else { return (nil, source, 0) }
        let metadata = content[..<end.lowerBound].trimmingCharacters(in: .newlines)
        let skipped = source[..<end.lowerBound].utf8.count { $0 == 0x0A }
        return (metadata.isEmpty ? nil : metadata, String(content[end.upperBound...]), skipped)
    }
}
