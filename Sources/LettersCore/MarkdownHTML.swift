import Foundation

/// Collects the blocks of a Markdown text and reads the HTML in it: the tags README files use for logos, centered
/// titles, tables and lists. Other tags are dropped and their text stays. Tags may stay open across Markdown blocks,
/// like a centered `<div>` around a heading.
struct MarkdownHTMLReader {
    private(set) var blocks: [MarkdownBlock] = []

    private struct Frame {
        var name: String
        /// Markdown containers the tag was opened in; it ends with them.
        var base: [MarkdownBlock.Container]
        var alignment: MarkdownBlock.Alignment?
        var headingLevel: Int?
        var container: MarkdownBlock.Container?
        /// Number of the next item, for lists.
        var list: (id: Int, isOrdered: Bool, next: Int)?
    }

    private struct Table {
        var rows: [[[MarkdownSpan]]] = []
        var alignments: [Int: MarkdownBlock.Alignment] = [:]
        var hasHeader = false
        var isInCell = false
        var containers: [MarkdownBlock.Container] = []
        var line = 1
    }

    private struct InlineTag {
        var name: String
        var style: MarkdownSpan.Style
        var link: URL?
    }

    /// Tags open at the same time. Further ones only end the line, because every text looks through all of them.
    private static let maxOpenTags = 200

    private var frames: [Frame] = []
    private var inlineTags: [InlineTag] = []
    private var table: Table?
    private var spans: [MarkdownSpan] = []
    private var base: [MarkdownBlock.Container] = []
    private var line = 1
    /// Line where the current unflushed HTML block started.
    private var blockLine = 1
    /// Own IDs count down, those of the Markdown parser count up.
    private var lastID = 0
    // A pattern written where it is used would be compiled every time.
    private let whitespace = /[ \t\n]+/
    private let trailingSpace = /[ \u{2028}]+$/

    // MARK: - Markdown

    /// Adds a Markdown block, inside the HTML around it.
    mutating func add(_ block: MarkdownBlock) {
        enter(block.containers)
        // A paragraph ends where the next block starts.
        close("p")
        inlineTags = []
        guard table?.isInCell != true else { return addToCell(block) }
        var block = block
        block.containers = containers
        block.alignment = alignment
        if block.kind == .paragraph, let level = headingLevel {
            block.kind = .heading(level: level)
        }
        blocks.append(block)
    }

    /// Reads a tag inside a Markdown paragraph and returns what it stands for, if anything.
    mutating func inlineTag(_ html: String) -> MarkdownSpan? {
        var result: MarkdownSpan?
        MarkdownHTMLScanner.scan(html) { token in
            guard case .tag(let tag) = token else { return }
            result = inline(tag)
        }
        return result
    }

    /// Applies the open inline tags to a span of a Markdown paragraph.
    func styled(_ span: MarkdownSpan) -> MarkdownSpan {
        var span = span
        for tag in inlineTags {
            span.style.formUnion(tag.style)
            span.link = span.link ?? tag.link
        }
        return span
    }

    mutating func endInline() {
        inlineTags = []
    }

    private mutating func addToCell(_ block: MarkdownBlock) {
        var content = block.spans
        if case .code = block.kind {
            content = content.map { MarkdownSpan(text: $0.text.replacing("\n", with: "\u{2028}"), style: .code) }
        }
        spans = content
        flush()
    }

    // MARK: - HTML

    mutating func read(_ html: String, in containers: [MarkdownBlock.Container], line: Int) {
        enter(containers)
        self.line = line
        var skippedTag: String?
        MarkdownHTMLScanner.scan(html) { token in
            switch token {
            case .text(let text):
                if skippedTag == nil { add(text) }
                self.line += text.utf8.count { $0 == 0x0A }
            case .tag(let tag):
                if let name = skippedTag {
                    if tag.isClosing, tag.name == name { skippedTag = nil }
                } else if !tag.isClosing, ["script", "style", "template"].contains(tag.name) {
                    skippedTag = tag.name
                } else {
                    read(tag)
                }
                self.line += tag.newlines
            case .skipped(let newlines):
                self.line += newlines
            }
        }
        flush()
        inlineTags = []
    }

    mutating func finish() -> [MarkdownBlock] {
        flush()
        closeTable()
        return blocks
    }

    private mutating func add(_ text: String) {
        if isPreformatted {
            if spans.isEmpty { blockLine = line }
            spans.append(MarkdownSpan(text: MarkdownHTMLScanner.unescape(text)))
            return
        }
        let leadingNewlines = text.prefix(while: \.isWhitespace).utf8.count { $0 == 0x0A }
        var text = MarkdownHTMLScanner.unescape(text.replacing(whitespace, with: " "))
        if text.hasPrefix(" "), spans.last.map({ $0.image == nil && ($0.text.hasSuffix(" ") || $0.text.hasSuffix("\u{2028}")) }) ?? true {
            text.removeFirst()
        }
        guard !text.isEmpty else { return }
        if spans.isEmpty { blockLine = line + leadingNewlines }
        spans.append(styled(MarkdownSpan(text: text)))
    }

    /// Handles tags within a line. Returns a span for images and line breaks.
    private mutating func inline(_ tag: MarkdownHTMLScanner.Tag) -> MarkdownSpan? {
        let style: MarkdownSpan.Style
        switch tag.name {
        case "br": return MarkdownSpan(text: "\u{2028}")
        case "img":
            guard let url = tag["src"].flatMap(Self.url) else { return nil }
            var span = styled(MarkdownSpan(text: tag["alt"].map(MarkdownHTMLScanner.unescape) ?? "", image: url))
            span.imageWidth = tag["width"].flatMap(MarkdownSpan.Length.init)
            span.imageHeight = tag["height"].flatMap(MarkdownSpan.Length.init)
            return span
        case "a": style = []
        case "b", "strong": style = .bold
        case "i", "em", "cite", "var", "dfn": style = .italic
        case "code", "kbd", "samp", "tt": style = .code
        case "s", "del", "strike": style = .strikethrough
        case "sup": style = .superscript
        case "sub": style = .subscript
        default: return nil
        }
        if tag.isClosing {
            if let index = inlineTags.lastIndex(where: { $0.name == tag.name }) { inlineTags.remove(at: index) }
        } else if inlineTags.count < Self.maxOpenTags {
            inlineTags.append(InlineTag(name: tag.name, style: style, link: tag["href"].flatMap(Self.url)))
        }
        return nil
    }

    private static func url(_ string: String) -> URL? {
        URL(string: MarkdownHTMLScanner.unescape(string).trimmingCharacters(in: .whitespaces))
    }

    private mutating func read(_ tag: MarkdownHTMLScanner.Tag) {
        switch tag.name {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            if tag.isClosing { close(tag.name) } else { open(tag, headingLevel: tag.name.last?.wholeNumberValue) }
        case "p", "div", "center", "section", "article", "header", "footer", "main", "nav", "aside", "figure", "figcaption",
             "details", "address", "dl", "dt", "dd", "pre":
            if tag.isClosing { close(tag.name) } else { open(tag) }
        case "summary":
            if tag.isClosing {
                close(tag.name)
            } else {
                open(tag)
                if inlineTags.count < Self.maxOpenTags { inlineTags.append(InlineTag(name: tag.name, style: .bold)) }
            }
        case "blockquote":
            if tag.isClosing { close(tag.name) } else { open(tag, container: .quote(id: newID())) }
        case "ul", "ol":
            if tag.isClosing {
                close(tag.name)
            } else {
                open(tag, list: (newID(), tag.name == "ol", tag["start"].flatMap { Int32($0) }.map(Int.init) ?? 1))
            }
        case "li":
            close("li", within: ["ul", "ol"])
            guard !tag.isClosing, let index = frames.lastIndex(where: { $0.list != nil }), let list = frames[index].list else { return flush() }
            frames[index].list!.next += 1
            open(tag, container: .item(id: newID(), listID: list.id, marker: list.isOrdered ? .number(list.next) : .bullet))
        case "hr":
            flush()
            guard table == nil else { return }
            blocks.append(MarkdownBlock(kind: .rule, containers: containers, spans: [], line: line))
        case "table":
            flush()
            // A table in a table is read as its text.
            if tag.isClosing { closeTable() } else if table == nil { table = Table(containers: containers, line: line) }
        case "tr":
            closeCell()
            if !tag.isClosing { table?.rows.append([]) }
        case "td", "th":
            closeCell()
            if !tag.isClosing { openCell(tag) }
        default:
            if let span = inline(tag) {
                if spans.isEmpty { blockLine = line }
                spans.append(span)
            }
        }
    }

    // MARK: - Open tags

    private var alignment: MarkdownBlock.Alignment { frames.last { $0.alignment != nil }?.alignment ?? .left }
    private var headingLevel: Int? { frames.last { $0.headingLevel != nil }?.headingLevel }
    private var isPreformatted: Bool { frames.contains { $0.name == "pre" } }

    private var containers: [MarkdownBlock.Container] {
        guard let outer = frames.first?.base else { return base }
        return outer + frames.compactMap(\.container) + base.dropFirst(outer.count)
    }

    private mutating func newID() -> Int {
        lastID -= 1
        return lastID
    }

    /// Goes on in these Markdown containers. Tags left open in others end.
    private mutating func enter(_ containers: [MarkdownBlock.Container]) {
        if let end = frames.firstIndex(where: { !containers.starts(with: $0.base) }) { frames.removeSubrange(end...) }
        base = containers
    }

    private mutating func open(
        _ tag: MarkdownHTMLScanner.Tag, headingLevel: Int? = nil, container: MarkdownBlock.Container? = nil, list: (id: Int, isOrdered: Bool, next: Int)? = nil
    ) {
        flush()
        if frames.last?.name == "p" { frames.removeLast() }
        guard frames.count < Self.maxOpenTags else { return }
        let alignment = tag.name == "center" ? .center : tag.alignment
        frames.append(Frame(name: tag.name, base: base, alignment: alignment, headingLevel: headingLevel, container: container, list: list))
    }

    private mutating func close(_ name: String, within outer: Set<String> = []) {
        flush()
        if name == "summary" { inlineTags.removeAll { $0.name == name } }
        guard let index = frames.lastIndex(where: { $0.name == name || outer.contains($0.name) }), frames[index].name == name else { return }
        frames.removeSubrange(index...)
    }

    /// Ends the current block, or the current line of a table cell.
    private mutating func flush() {
        defer { spans = [] }
        while let last = spans.last, last.image == nil, !isPreformatted {
            let text = last.text.replacing(trailingSpace, with: "")
            if text.isEmpty { spans.removeLast(); continue }
            spans[spans.count - 1].text = text
            break
        }
        guard spans.contains(where: { $0.image != nil || !$0.text.allSatisfy(\.isWhitespace) }) else { return }
        if table != nil {
            guard table!.isInCell else { return }
            let row = table!.rows.count - 1, column = table!.rows[row].count - 1
            if !table!.rows[row][column].isEmpty { table!.rows[row][column].append(MarkdownSpan(text: "\u{2028}")) }
            table!.rows[row][column] += spans
            return
        }
        var block = MarkdownBlock(kind: .paragraph, containers: containers, spans: spans, line: blockLine, alignment: alignment)
        if isPreformatted {
            block.kind = .code(language: nil)
            block.spans = [MarkdownSpan(text: spans.map(\.text).joined().trimmingCharacters(in: .newlines))]
        } else if let level = headingLevel {
            block.kind = .heading(level: level)
        }
        blocks.append(block)
    }

    // MARK: - Tables

    private mutating func openCell(_ tag: MarkdownHTMLScanner.Tag) {
        guard table != nil else { return }
        if table!.rows.isEmpty { table!.rows.append([]) }
        let row = table!.rows.count - 1
        if row == 0, tag.name == "th" { table!.hasHeader = true }
        let column = table!.rows[row].count
        if table!.alignments[column] == nil { table!.alignments[column] = tag.alignment }
        // The text goes to the last column of a cell that spans several, so nothing has to be merged.
        table!.rows[row].append([])
        table!.isInCell = true
    }

    private mutating func closeCell() {
        flush()
        table?.isInCell = false
        inlineTags = []
    }

    private mutating func closeTable() {
        closeCell()
        guard let table else { return }
        self.table = nil
        var rows = table.rows.filter { !$0.isEmpty }
        guard let columns = rows.map(\.count).max() else { return }
        if !table.hasHeader { rows.insert([], at: 0) }
        rows = rows.map { $0 + Array(repeating: [], count: columns - $0.count) }
        let alignments = (0..<columns).map { table.alignments[$0] ?? .left }
        blocks.append(MarkdownBlock(kind: .table(MarkdownTable(alignments: alignments, rows: rows)), containers: table.containers, spans: [], line: table.line))
    }
}

/// Splits HTML into tags and text. Comments and declarations are left out.
enum MarkdownHTMLScanner {
    struct Tag {
        var name: String
        var isClosing: Bool
        var attributes: [String: String]
        var newlines = 0

        subscript(name: String) -> String? { attributes[name] }

        var alignment: MarkdownBlock.Alignment? {
            let value = self["align"] ?? self["style"]?.firstMatch(of: /text-align:\s*([a-z]+)/).map { String($0.1) }
            return switch value?.lowercased() {
            case "center", "middle": .center
            case "right", "end": .right
            case "left", "start": .left
            default: nil
            }
        }
    }

    enum Token {
        case text(String)
        case tag(Tag)
        case skipped(newlines: Int)
    }

    // Compiled once, as that takes longer than reading a tag. A regex without captured state is safe to share.
    // Broken tags must not be read to the end of the text again and again: a tag ends at the next `<` outside quotes, and
    // names are read once (`(?>`) or up to a length.
    private nonisolated(unsafe) static let tagPattern = /<(\/?)((?>[A-Za-z][A-Za-z0-9-]*))((?:[^<>"']|"[^"]*"|'[^']*')*)>/
    private nonisolated(unsafe) static let attributePattern = /((?>[A-Za-z_:@][\w:.@-]{0,40}))\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/

    static func scan(_ html: String, _ body: (Token) -> Void) {
        func attributes(_ text: Substring) -> [String: String] {
            var result: [String: String] = [:]
            for match in text.matches(of: attributePattern) {
                let value = match.2 ?? match.3 ?? match.4 ?? ""
                result[match.1.lowercased()] = String(value)
            }
            return result
        }
        var rest = html[...]
        var text = ""
        func endText() {
            if !text.isEmpty { body(.text(text)) }
            text = ""
        }
        while let start = rest.firstIndex(of: "<") {
            text += rest[..<start]
            rest = rest[start...]
            if rest.hasPrefix("<!--") {
                endText()
                let next = rest.firstRange(of: "-->")?.upperBound ?? rest.endIndex
                body(.skipped(newlines: rest[..<next].utf8.count { $0 == 0x0A }))
                rest = rest[next...]
            } else if rest.hasPrefix("<!") || rest.hasPrefix("<?") {
                endText()
                let next = rest.firstIndex(of: ">").map { rest.index(after: $0) } ?? rest.endIndex
                body(.skipped(newlines: rest[..<next].utf8.count { $0 == 0x0A }))
                rest = rest[next...]
            } else if let match = rest.prefixMatch(of: tagPattern) {
                endText()
                let newlines = rest[match.range].utf8.count { $0 == 0x0A }
                body(.tag(Tag(name: match.2.lowercased(), isClosing: !match.1.isEmpty, attributes: attributes(match.3), newlines: newlines)))
                rest = rest[match.range.upperBound...]
            } else {
                text.append("<")
                rest = rest.dropFirst()
            }
        }
        text += rest
        endText()
    }

    private static let entities = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "copy": "©", "reg": "®", "trade": "™",
        "mdash": "—", "ndash": "–", "hellip": "…", "middot": "·", "bull": "•", "times": "×", "deg": "°", "check": "✓",
        "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓", "laquo": "«", "raquo": "»", "emsp": "\u{2003}", "ensp": "\u{2002}",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
    ]

    static func unescape(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text.replacing(/&(?:#(\d+)|#[xX]([0-9A-Fa-f]+)|([A-Za-z]+));/) { match in
            if let name = match.3 { return entities[String(name)] ?? String(match.0) }
            let code = match.1.flatMap { UInt32($0) } ?? match.2.flatMap { UInt32($0, radix: 16) }
            return code.flatMap(Unicode.Scalar.init).map { String($0) } ?? String(match.0)
        }
    }
}
