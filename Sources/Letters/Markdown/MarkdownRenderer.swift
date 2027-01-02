import Cocoa
import LettersCore

extension NSAttributedString.Key {
    /// Line in the Markdown source a block starts at.
    static let sourceLine = NSAttributedString.Key("letters.sourceLine")
    /// What a formula or diagram is copied as.
    static let markdownSource = NSAttributedString.Key("letters.markdownSource")
}

/// The box of a task. A cell, because those report clicks.
final class TaskBox: NSTextAttachmentCell {
    private nonisolated let offset: CGFloat

    init(_ image: NSImage?, label: String, offset: CGFloat) {
        self.offset = offset
        super.init(imageCell: image)
        setAccessibilityLabel(label)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    override nonisolated func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: offset) }
}

/// Turns parsed Markdown into styled text. Type sizes, weight and space carry the structure; measures are in ems of
/// the reading font.
@MainActor
struct MarkdownRenderer {
    let font: NSFont
    /// Folder relative image paths start from.
    let folder: URL?
    /// Web images by their address. Those that aren't there are shown as links.
    var webImages: [URL: WebImages.State] = [:]
    /// Images on this Mac by their file. Others are shown as links.
    var localImages: [URL: NSImage] = [:]
    /// Whether tasks can be checked off.
    var hasClickableTasks = false
    /// When code stops getting colors, so that text made to be slow can't hold up the app.
    private let colorDeadline = ContinuousClock.now + .seconds(1)
    /// Deeper quotes and lists can't be read, and take long to lay out.
    private static let maxDepth = 30
    private static let maxBlankLines = 20
    /// Larger tables are shown as text.
    private static let (maxColumns, maxCells) = (100, 30_000)

    private var em: CGFloat { font.pointSize }
    private var listIndent: CGFloat { (em * 1.6).rounded() }
    private var lineSpacing: CGFloat { (em * 0.42).rounded() }

    /// The text, and where the headings are by their GitHub-style anchor.
    func render(_ blocks: [MarkdownBlock]) -> (text: NSAttributedString, anchors: [String: Int]) {
        let result = NSMutableAttributedString()
        var anchors: [String: Int] = [:]
        var anchorCounts: [String: Int] = [:]
        var quotes: [Int: NSTextBlock] = [:]
        var markedItems: Set<Int> = []

        for (index, block) in blocks.enumerated() {
            let next = index + 1 < blocks.count ? blocks[index + 1] : nil
            // The space after a block belongs to the outermost quote that ends with it.
            let gap = gap(after: block, before: next)
            let endingQuote = quoteIDs(block).first { id in next.map { !quoteIDs($0).contains(id) } ?? true }
            let spacing = endingQuote == nil ? gap : 0

            var textBlocks: [NSTextBlock] = []
            var indent: CGFloat = 0
            /// Of the items that start with this block, and where their text starts. Several share a line, like "1. - a".
            var markers: [(text: NSAttributedString, indent: CGFloat)] = []
            var isDone = false

            func appendMarkers(to style: NSMutableParagraphStyle) {
                guard let first = markers.first else { return }
                // Long ones, like "viii.", start further left, so that the text stays in line.
                let room = first.text.length > 3 ? max(listIndent, (first.text.size().width + em * 0.4).rounded(.up)) : listIndent
                style.firstLineHeadIndent = max(0, first.indent - room)
                style.tabStops = markers.map { NSTextTab(textAlignment: .left, location: $0.indent) }
                for marker in markers {
                    result.append(marker.text)
                    result.append(NSAttributedString(string: "\t", attributes: [.font: font]))
                }
                markers = []
            }
            /// For blocks that can't have them on their own first line.
            func flushMarkerLine() {
                guard !markers.isEmpty else { return }
                let lineStart = result.length
                let style = NSMutableParagraphStyle()
                style.lineSpacing = lineSpacing
                style.paragraphSpacing = (em * 0.2).rounded()
                style.textBlocks = textBlocks
                style.headIndent = indent
                appendMarkers(to: style)
                result.append(NSAttributedString(string: "\n", attributes: [.font: font]))
                result.addAttributes([.paragraphStyle: style, .sourceLine: block.line], range: NSRange(location: lineStart, length: result.length - lineStart))
            }

            var numberedLevel = 0
            for container in block.containers.prefix(Self.maxDepth) {
                switch container {
                case .quote(let id):
                    flushMarkerLine()
                    let quote = quotes[id] ?? QuoteBlock(indent: indent, padding: em)
                    quotes[id] = quote
                    if id == endingQuote { quote.set(gap, .margin, .maxY) }
                    textBlocks.append(quote)
                    indent = 0
                    numberedLevel = 0
                case .item(let id, _, let marker):
                    indent += listIndent
                    if markedItems.insert(id).inserted {
                        markers.append((markerText(marker, level: numberedLevel), indent))
                        isDone = marker == .task(done: true)
                    }
                    if case .number = marker { numberedLevel += 1 }
                }
            }

            var start = result.length
            let style = NSMutableParagraphStyle()
            style.lineSpacing = lineSpacing
            style.paragraphSpacing = spacing
            style.textBlocks = textBlocks
            style.headIndent = indent
            style.firstLineHeadIndent = indent
            style.defaultTabInterval = listIndent
            style.lineBreakStrategy = .standard
            style.alignment = Self.textAlignment(block.alignment)

            func appendCode(language: String?) {
                flushMarkerLine()
                start = result.length
                style.textBlocks = textBlocks + [CodeBlock(indent: indent, padding: em, spacing: spacing)]
                setPlain(style)
                result.append(code(block.spans.first?.text ?? "", language: language))
            }

            switch block.kind {
            case .paragraph:
                appendMarkers(to: style)
                result.append(inline(block.spans, font: font, color: isDone || !textBlocks.isEmpty ? Palette.textSecondary : Palette.text))
            case .heading(let level):
                appendMarkers(to: style)
                let headingFont = headingFont(level)
                style.lineSpacing = (headingFont.pointSize * 0.15).rounded()
                result.append(inline(block.spans, font: headingFont, color: level > 4 ? Palette.textSecondary : Palette.text))
                addAnchor(for: block, at: start, to: &anchors, counts: &anchorCounts)
            case .code(let language):
                if let source = Self.diagramSource(block), let diagram = DiagramStore.shared.diagram(for: source) {
                    if indent == 0 { style.alignment = .center }
                    appendMarkers(to: style)
                    result.append(attachment(DiagramCell(diagram, fontSize: em), font: font, source: "```mermaid\n\(source)\n```"))
                    break
                }
                appendCode(language: language)
            case .math:
                guard let span = block.spans.first, let formula = formula(span, font: font, color: textBlocks.isEmpty ? Palette.text : Palette.textSecondary) else {
                    appendCode(language: nil)
                    break
                }
                if indent == 0 { style.alignment = .center }
                appendMarkers(to: style)
                result.append(formula)
            case .metadata:
                setPlain(style)
                let metadata = DrawnBlock()
                metadata.set(spacing, .margin, .maxY)
                style.textBlocks = [metadata]
                result.append(NSAttributedString(string: block.spans.first?.text ?? "", attributes: [.font: Self.codeFont(for: font), .foregroundColor: Palette.textMuted]))
            case .rule:
                flushMarkerLine()
                start = result.length
                style.textBlocks = textBlocks + [RuleBlock(indent: indent, spacing: spacing)]
                setPlain(style)
                result.append(NSAttributedString(string: "\u{200B}", attributes: [.font: NSFont.systemFont(ofSize: 1)]))
            case .table(let table) where table.alignments.count > Self.maxColumns || table.rows.count * table.alignments.count > Self.maxCells:
                flushMarkerLine()
                start = result.length
                setPlain(style)
                let rows = table.rows.map { row in row.map { $0.map(\.text).joined() }.joined(separator: " | ") }
                result.append(NSAttributedString(string: rows.joined(separator: "\u{2028}"), attributes: [.font: Self.codeFont(for: font), .foregroundColor: Palette.text]))
            case .table(let table):
                flushMarkerLine()
                start = result.length
                append(table, to: result, in: textBlocks, indent: indent, spacing: spacing)
                result.addAttribute(.sourceLine, value: block.line, range: NSRange(location: start, length: result.length - start))
                continue
            }
            if next != nil { result.append(NSAttributedString(string: "\n", attributes: [.font: font])) }
            let range = NSRange(location: start, length: result.length - start)
            result.addAttributes([.paragraphStyle: style, .sourceLine: block.line], range: range)
        }
        return (result, anchors)
    }

    /// Nil for other blocks.
    static func diagramSource(_ block: MarkdownBlock) -> String? {
        if case .code(let language?) = block.kind, language.lowercased() == "mermaid" { block.spans.first?.text } else { nil }
    }

    /// Text inside its own block: the block sets the space and indent around it.
    private func setPlain(_ style: NSMutableParagraphStyle) {
        style.paragraphSpacing = 0
        style.headIndent = 0
        style.firstLineHeadIndent = 0
        style.lineSpacing = (em * 0.3).rounded()
    }

    // MARK: - Space

    private func gap(after block: MarkdownBlock, before next: MarkdownBlock?) -> CGFloat {
        guard let next else { return 0 }
        // The first empty line is the usual space. Each further one adds a line.
        let more = (em * 1.6).rounded() * CGFloat(min(max(next.blankLinesBefore - 1, 0), Self.maxBlankLines))
        if case .heading(let level) = next.kind { return max((em * (level <= 2 ? 2.2 : 1.7)).rounded(), em.rounded() + more) }
        if case .heading(let level) = block.kind { return (em * (level == 1 ? 0.9 : 0.6)).rounded() + more }
        // The title of an alert belongs to the text below it.
        if case .quote? = block.containers.last, block.containers == next.containers, block.spans.map(\.style) == [.bold] {
            return (em * 0.35).rounded()
        }
        // Also between lists of different kinds.
        if next.blankLinesBefore == 0, isInList(block), isInList(next) {
            return (em * (block.kind == .paragraph && next.kind == .paragraph ? 0.35 : 0.7)).rounded()
        }
        return em.rounded() + more
    }

    private static func textAlignment(_ alignment: MarkdownBlock.Alignment) -> NSTextAlignment {
        switch alignment {
        case .left: .natural
        case .center: .center
        case .right: .right
        }
    }

    private func isInList(_ block: MarkdownBlock) -> Bool {
        block.containers.contains { if case .item = $0 { true } else { false } }
    }

    private func quoteIDs(_ block: MarkdownBlock) -> [Int] {
        block.containers.compactMap { if case .quote(let id) = $0 { id } else { nil } }
    }

    // MARK: - Fonts

    /// The reading font if it is monospaced, otherwise the system's, slightly smaller to match the text around it.
    static func codeFont(for font: NSFont, scale: CGFloat = 0.9) -> NSFont {
        let size = (font.pointSize * scale * 2).rounded() / 2
        return font.isFixedPitch ? font.withSize(size) : .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private func headingFont(_ level: Int) -> NSFont {
        let scale: CGFloat = switch level {
        case 1: 1.75
        case 2: 1.35
        case 3: 1.13
        default: 1
        }
        return font.withSize((em * scale).rounded()).adding(.bold)
    }

    // MARK: - Inline text

    private func inline(_ spans: [MarkdownSpan], font: NSFont, color: NSColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for span in spans {
            if let url = span.image {
                if let image = webImage(span) ?? localImage(span) {
                    result.append(attachment(image, font: font, link: span.link))
                    continue
                }
                // The description of an image that isn't there links to it.
                result.append(NSAttributedString(string: span.text.isEmpty ? url.lastPathComponent : span.text, attributes: [
                    .font: font, .foregroundColor: Palette.textSecondary, .link: span.link ?? url,
                ]))
                continue
            }
            if let formula = formula(span, font: font, color: color) {
                result.append(formula)
                continue
            }
            var spanFont = font
            if span.style.contains(.bold) { spanFont = spanFont.adding(.bold) }
            if span.style.contains(.italic) { spanFont = spanFont.adding(.italic) }
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            if span.style.contains(.code) {
                spanFont = Self.codeFont(for: spanFont)
                attributes[.inlineCode] = true
            }
            if !span.style.isDisjoint(with: [.superscript, .subscript]) {
                spanFont = spanFont.withSize((font.pointSize * 0.75).rounded())
                attributes[.baselineOffset] = font.pointSize * (span.style.contains(.superscript) ? 0.35 : -0.15)
            }
            attributes[.font] = spanFont
            if span.style.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attributes[.foregroundColor] = Palette.textSecondary
            }
            attributes[.link] = span.link
            let start = result.length
            result.append(NSAttributedString(string: span.text, attributes: attributes))
            if span.style.contains(.code), !span.text.isEmpty {
                // Room for the background, so it doesn't touch the text around it.
                for end in [start, result.length] where end > 0 {
                    let last = (result.string as NSString).rangeOfComposedCharacterSequence(at: end - 1)
                    result.addAttribute(.kern, value: DocumentLayoutManager.inlineCodeSpace, range: last)
                }
            }
        }
        return result
    }

    /// Nil for other text and for formulas that can't be drawn, which show their source.
    private func formula(_ span: MarkdownSpan, font: NSFont, color: NSColor) -> NSAttributedString? {
        guard let math = span.math, let cell = MathCell(math, font: font, color: color) else { return nil }
        return attachment(cell, font: font, source: span.text, link: span.link)
    }

    /// `source`: what it is copied as.
    private func attachment(_ cell: NSTextAttachmentCell, font: NSFont, source: String? = nil, link: URL? = nil) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.attachmentCell = cell
        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        attributes[.markdownSource] = source
        attributes[.link] = link
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttributes(attributes, range: result.fullRange)
        return result
    }

    private func webImage(_ span: MarkdownSpan) -> ImageCell? {
        switch span.image.flatMap({ webImages[$0] }) {
        case .loaded(let image):
            return ImageCell(image: image, label: span.text, width: span.imageWidth, height: span.imageHeight)
        case .loading:
            // Keeps its place free if the size is known, so the text below doesn't move.
            guard case .points(let width) = span.imageWidth, case .points(let height) = span.imageHeight else { return nil }
            return ImageCell(image: nil, size: NSSize(width: width, height: height), label: span.text, width: span.imageWidth, height: span.imageHeight)
        case .failed, nil:
            return nil
        }
    }

    private func localImage(_ span: MarkdownSpan) -> ImageCell? {
        guard let file = span.image.flatMap({ MarkdownLink.image($0, relativeTo: folder) }), let image = localImages[file] else { return nil }
        return ImageCell(image: image, label: span.text, width: span.imageWidth, height: span.imageHeight)
    }

    /// `level`: how many numbered items are around it.
    private func markerText(_ marker: MarkdownBlock.Marker, level: Int) -> NSAttributedString {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Palette.textMuted]
        switch marker {
        case .bullet:
            return NSAttributedString(string: "•", attributes: attributes)
        case .number(let number):
            return NSAttributedString(string: Self.number(number, level: level) + ".", attributes: attributes)
        case .task(let done):
            let label = done ? "Done" : "To do"
            let symbol = NSImage.symbol(done ? "checkmark.square.fill" : "square", pointSize: em * 0.95, label: label)
            let image = symbol?.withSymbolConfiguration(.init(paletteColors: done ? [Palette.bg, Palette.textMuted] : [Palette.textMuted]).applying(symbol!.symbolConfiguration))
            let box = TaskBox(image, label: label, offset: (font.descender * 0.75).rounded())
            let result = NSMutableAttributedString(attributedString: attachment(box, font: font))
            if hasClickableTasks { result.addAttribute(.cursor, value: NSCursor.pointingHand, range: result.fullRange) }
            result.addAttributes(attributes, range: result.fullRange)
            return result
        }
    }

    /// 1, a, i, and the same again for deeper levels.
    private static func number(_ number: Int, level: Int) -> String {
        switch level % 3 {
        case 1 where number > 0:
            var (rest, letters) = (number, "")
            while rest > 0 {
                letters = String(UnicodeScalar(UInt8(ascii: "a") + UInt8((rest - 1) % 26))) + letters
                rest = (rest - 1) / 26
            }
            return letters
        case 2 where (1..<4000).contains(number):
            let numerals = [(1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"), (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")]
            var (rest, roman) = (number, "")
            for (value, numeral) in numerals {
                roman += String(repeating: numeral, count: rest / value)
                rest %= value
            }
            return roman
        default:
            return "\(number)"
        }
    }

    private func addAnchor(for block: MarkdownBlock, at location: Int, to anchors: inout [String: Int], counts: inout [String: Int]) {
        let base = MarkdownLink.anchor(for: block.spans.map(\.text).joined())
        var count = counts[base] ?? 0
        var anchor = count == 0 ? base : "\(base)-\(count)"
        while anchors[anchor] != nil {
            count += 1
            anchor = "\(base)-\(count)"
        }
        anchors[anchor] = location
        counts[base] = count + 1
    }

    // MARK: - Code

    private func code(_ code: String, language: String?) -> NSAttributedString {
        let result = NSMutableAttributedString(string: code, attributes: [.font: Self.codeFont(for: font), .foregroundColor: Palette.text])
        if let language = language.flatMap(CodeHighlighter.language), result.length <= CodeHighlighter.maxLength {
            for item in CodeHighlighter.colors(for: code, language: language, until: colorDeadline) where NSMaxRange(item.range) <= result.length {
                result.addAttribute(.foregroundColor, value: item.role.color, range: item.range)
            }
        }
        return result
    }

    // MARK: - Tables

    /// Only a hairline under each row; the first column starts at the text's edge.
    private func append(_ table: MarkdownTable, to result: NSMutableAttributedString, in outer: [NSTextBlock], indent: CGFloat, spacing: CGFloat) {
        // A table without header has an empty first row.
        let rows = table.rows.enumerated().filter { $0.offset > 0 || $0.element.contains { !$0.isEmpty } }
        let texts = rows.map { row, cells in
            cells.map { inline($0, font: row == 0 ? font.adding(.bold) : font, color: Palette.text) }
        }
        let gap = (em * 1.6).rounded()
        let textTable = FittingTable(texts, columns: table.alignments.count, em: em, gap: gap, indent: indent)

        for (row, cells) in texts.enumerated() {
            for (column, content) in cells.enumerated() {
                let cell = NSTextTableBlock(table: textTable, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.verticalAlignment = .topAlignment
                textTable.cells.add(cell)
                cell.set((em * 0.5).rounded(), .padding, .minY)
                cell.set((em * 0.5).rounded(), .padding, .maxY)
                if column < table.alignments.count - 1 {
                    cell.set(gap, .padding, .maxX)
                }
                // AppKit ignores margins of the table itself.
                if column == 0 { cell.set(indent, .margin, .minX) }
                if row == texts.count - 1 {
                    cell.set(spacing, .margin, .maxY)
                } else {
                    cell.set(1, .border, .maxY)
                    cell.setBorderColor(Palette.hairline, for: .maxY)
                }
                let style = NSMutableParagraphStyle()
                style.textBlocks = outer + [cell]
                style.lineSpacing = (em * 0.25).rounded()
                style.alignment = Self.textAlignment(table.alignments[column])
                let text = NSMutableAttributedString(attributedString: content)
                text.append(NSAttributedString(string: "\n", attributes: [.font: font]))
                text.addAttribute(.paragraphStyle, value: style, range: text.fullRange)
                result.append(text)
            }
        }
    }
}

extension NSFont {
    func adding(_ trait: NSFontDescriptor.SymbolicTraits) -> NSFont {
        NSFont(descriptor: fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(trait)), size: pointSize) ?? self
    }

    /// Average width of a character in running text.
    var averageCharacterWidth: CGFloat {
        let sample = "The quick brown fox jumps over the lazy dog, and then it reads a few more lines of an ordinary text. "
        return (sample as NSString).size(withAttributes: [.font: self]).width / CGFloat(sample.count)
    }
}

extension NSAttributedString {
    var fullRange: NSRange { NSRange(location: 0, length: length) }
}

// MARK: - Text blocks

private extension NSTextBlock {
    func set(_ value: CGFloat, _ layer: NSTextBlock.Layer, _ edge: NSRectEdge) {
        setWidth(value, type: .absoluteValueType, for: layer, edge: edge)
    }
}

/// A table that fits its columns to the space there is whenever it is laid out, so it follows the width of the window.
private final class FittingTable: NSTextTable {
    let cells = NSHashTable<NSTextTableBlock>.weakObjects()
    private let em: CGFloat
    private let gap: CGFloat
    private let indent: CGFloat
    private let rows: [[NSAttributedString]]
    private let sizes: [[CGFloat]]
    private var fittedWidth: CGFloat?

    /// `gap`: space after all columns but the last one; `indent`: space before the first one.
    init(_ rows: [[NSAttributedString]], columns: Int, em: CGFloat, gap: CGFloat, indent: CGFloat) {
        (self.rows, self.em, self.gap, self.indent) = (rows, em, gap, indent)
        sizes = rows.map { row in row.map { $0.size().width.rounded(.up) + 2 } }
        super.init()
        numberOfColumns = columns
        layoutAlgorithm = .automaticLayoutAlgorithm
        hidesEmptyCells = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func rect(
        for block: NSTextTableBlock, layoutAt startingPoint: NSPoint, in rect: NSRect,
        textContainer: NSTextContainer, characterRange charRange: NSRange
    ) -> NSRect {
        if rect.width != fittedWidth, rect.width > 0 {
            fittedWidth = rect.width
            let widths = columnWidths(available: max(1, rect.width - indent))
            for cell in cells.allObjects {
                let column = cell.startingColumn
                let content = max(1, widths[column] - (column < widths.count - 1 ? gap : 0))
                // In percent, so tables pasted elsewhere fit there too.
                cell.setValue(content / rect.width * 100, type: .percentageValueType, for: .width)
            }
        }
        return super.rect(for: block, layoutAt: startingPoint, in: rect, textContainer: textContainer, characterRange: charRange)
    }

    /// The width of each column's text on a single line.
    private lazy var fullWidths: [CGFloat] = widest(sizes)

    private lazy var longestWords: [CGFloat] = {
        var widest = Array(repeating: em, count: numberOfColumns)
        for (row, rowSizes) in zip(rows, sizes) {
            for (column, text) in row.enumerated() where rowSizes[column] > widest[column] {
                var longest: CGFloat = 0
                text.string.enumerateSubstrings(in: text.string.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, range, _ in
                    let word = text.attributedSubstring(from: NSRange(range, in: text.string))
                    longest = max(longest, word.size().width.rounded(.up) + 8)
                }
                text.enumerateAttribute(.attachment, in: text.fullRange) { value, _, _ in
                    guard let cell = (value as? NSTextAttachment)?.attachmentCell as? MathCell else { return }
                    longest = max(longest, cell.cellSize().width + 2)
                }
                widest[column] = max(widest[column], longest)
            }
        }
        for column in 0..<max(0, numberOfColumns - 1) { widest[column] += gap }
        return widest
    }()

    /// The widest cell of each column, with the space after it.
    private func widest(_ sizes: [[CGFloat]]) -> [CGFloat] {
        var result = Array(repeating: em, count: numberOfColumns)
        for row in sizes {
            for (column, size) in row.enumerated() { result[column] = max(result[column], size) }
        }
        for column in 0..<max(0, numberOfColumns - 1) { result[column] += gap }
        return result
    }

    /// Columns as wide as their text if there is room. Otherwise those with little text stay on one line; the others get
    /// their longest word, and those with more text share the rest.
    private func columnWidths(available: CGFloat) -> [CGFloat] {
        guard fullWidths.reduce(0, +) > available else { return fullWidths }
        // Words are measured with some room, so a single one can be wider than the text.
        let longestWords = zip(longestWords, fullWidths).map { min($0, $1) }
        var least = longestWords.reduce(0, +)
        guard least < available else { return capped(longestWords, total: available) }

        var (widths, rest, others) = (fullWidths, available, Array(fullWidths.indices))
        for column in fullWidths.indices.sorted(by: { fullWidths[$0] < fullWidths[$1] }) {
            let full = fullWidths[column]
            guard full <= rest / CGFloat(others.count), rest - full >= least - longestWords[column] else { break }
            rest -= full
            least -= longestWords[column]
            others.removeAll { $0 == column }
        }
        let most = others.reduce(0) { $0 + fullWidths[$1] }
        for column in others where most > least {
            widths[column] = longestWords[column] + (fullWidths[column] - longestWords[column]) * (rest - least) / (most - least)
        }
        return widths
    }

    /// Narrows only the widest columns, so the others keep their words whole.
    private func capped(_ widths: [CGFloat], total: CGFloat) -> [CGFloat] {
        var (rest, cap) = (total, total)
        for (index, width) in widths.sorted().enumerated() {
            cap = rest / CGFloat(widths.count - index)
            if width >= cap { break }
            rest -= width
        }
        return widths.map { min($0, cap) }
    }
}

/// A block that draws its own background, inside its margins.
class DrawnBlock: NSTextBlock {
    override init() {
        super.init()
        // AppKit ignores a block without a width when its text has line spacing.
        setValue(100, type: .percentageValueType, for: .width)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func drawContent(in rect: NSRect) {}

    override func drawBackground(withFrame frameRect: NSRect, in controlView: NSView?, characterRange charRange: NSRange, layoutManager: NSLayoutManager) {
        drawContent(in: contentRect(in: frameRect))
    }

    /// The block's frame without its margins.
    func contentRect(in frameRect: NSRect) -> NSRect {
        var rect = frameRect
        rect.origin.x += width(for: .margin, edge: .minX)
        rect.size.width -= width(for: .margin, edge: .minX)
        rect.size.height -= width(for: .margin, edge: .maxY)
        return rect
    }
}

final class CodeBlock: DrawnBlock {
    convenience init(indent: CGFloat, padding: CGFloat, spacing: CGFloat) {
        self.init()
        set(indent, .margin, .minX)
        set(spacing, .margin, .maxY)
        for edge in [NSRectEdge.minX, .maxX] { set(padding, .padding, edge) }
        set((padding * 0.8).rounded(), .padding, .minY)
        set((padding * 0.5).rounded(), .padding, .maxY)  // the last line's spacing adds to it
    }

    override func drawContent(in rect: NSRect) {
        Palette.codeFill.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
    }
}

private final class QuoteBlock: DrawnBlock {
    convenience init(indent: CGFloat, padding: CGFloat) {
        self.init()
        set(indent, .margin, .minX)
        set(padding, .padding, .minX)
    }

    override func drawContent(in rect: NSRect) {
        Palette.hairline.setFill()
        NSBezierPath(roundedRect: NSRect(x: rect.minX, y: rect.minY, width: 2, height: rect.height), xRadius: 1, yRadius: 1).fill()
    }
}

private final class RuleBlock: DrawnBlock {
    convenience init(indent: CGFloat, spacing: CGFloat) {
        self.init()
        set(indent, .margin, .minX)
        set(spacing, .margin, .maxY)
    }

    override func drawContent(in rect: NSRect) {
        Palette.hairline.setFill()
        NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: 1).fill()
    }
}

/// An image no wider than the text, or its place while it is loading.
private final class ImageCell: NSTextAttachmentCell {
    private nonisolated let naturalSize: NSSize
    /// Share of the text's width, if the size is given that way.
    private nonisolated let fraction: CGFloat?

    convenience init(image: NSImage, label: String, width: MarkdownSpan.Length?, height: MarkdownSpan.Length?) {
        self.init(image: image, size: image.size, label: label, width: width, height: height)
    }

    init(image: NSImage?, size: NSSize, label: String, width: MarkdownSpan.Length?, height: MarkdownSpan.Length?) {
        var size = size
        var fraction: CGFloat?
        switch (width, height) {
        case (.points(let width), .points(let height)): size = NSSize(width: width, height: height)
        case (.points(let width), _): size = NSSize(width: width, height: size.height * width / size.width)
        case (.fraction(let share), _): fraction = share
        case (nil, .points(let height)): size = NSSize(width: size.width * height / size.height, height: height)
        default: break
        }
        naturalSize = size
        self.fraction = fraction
        super.init(imageCell: image)
        setAccessibilityLabel(label.isEmpty ? "Image" : label)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect, glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let available = max(1, lineFrag.width - position.x)
        let scale = min(fraction.map { $0 * lineFrag.width / naturalSize.width } ?? 1, available / naturalSize.width)
        return NSRect(x: 0, y: 0, width: (naturalSize.width * scale).rounded(), height: (naturalSize.height * scale).rounded())
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: cellFrame, xRadius: min(6, cellFrame.height / 8), yRadius: min(6, cellFrame.height / 8)).addClip()
        if let image {
            image.draw(in: cellFrame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            Palette.codeFill.setFill()
            cellFrame.fill(using: .sourceOver)
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
