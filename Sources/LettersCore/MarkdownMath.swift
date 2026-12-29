import Foundation

/// A LaTeX formula. The span it belongs to keeps the source, delimiters included.
public struct MarkdownMath: Equatable, Sendable {
    public var latex: String
    /// Set on its own line, from `$$…$$` or a "math" code block.
    public var isDisplay: Bool
}

/// Foundation doesn't know math and would read "_", "*" and "\\" in it as Markdown. So formulas are replaced by short
/// tokens before parsing and put back into the parsed blocks. The rules are GitHub's: `$…$`, `` $`…`$ `` and `$$…$$`,
/// with no space inside single dollar signs and no letter or digit right outside, so amounts of money stay text.
struct MarkdownMathReader {
    private struct Formula {
        var source: String
        var math: MarkdownMath
        /// Lines of the Markdown text it starts and ends in, from 1.
        var line: Int
        var endLine: Int
    }

    /// The Markdown text with tokens. It has the same number of lines.
    private(set) var text: String
    private var formulas: [Formula] = []

    /// Private use characters around the number of a formula.
    private static let (tokenStart, tokenEnd): (Character, Character) = ("\u{10F8A0}", "\u{10F8A1}")

    init(_ source: String) {
        text = source
        guard source.utf8.contains(UInt8(ascii: "$")), !source.contains(Self.tokenStart) else { return }
        var scanner = Scanner(source)
        scanner.scan()
        guard !scanner.formulas.isEmpty else { return }
        formulas = scanner.formulas
        text = String(decoding: scanner.output, as: UTF8.self)
    }

    // MARK: - Putting formulas back

    func restore(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        blocks.flatMap { block -> [MarkdownBlock] in
            var block = block
            switch block.kind {
            case .code(let language) where language?.lowercased() == "math":
                let latex = block.spans.map(\.text).joined()
                guard latex.contains(where: { !$0.isWhitespace }) else { return [block] }
                block.kind = .math
                block.spans = [MarkdownSpan(text: latex, math: MarkdownMath(latex: latex, isDisplay: true))]
            case .code, .metadata:
                block.spans = block.spans.map { span in
                    var span = span
                    span.text = sourceText(span.text)
                    return span
                }
            case .table(var table):
                table.rows = table.rows.map { $0.map(restore) }
                block.kind = .table(table)
            case .paragraph:
                block.spans = restore(block.spans)
                return split(block)
            default:
                block.spans = restore(block.spans)
            }
            return [block]
        }
    }

    private func restore(_ spans: [MarkdownSpan]) -> [MarkdownSpan] {
        spans.flatMap { span -> [MarkdownSpan] in
            guard span.text.contains(Self.tokenStart) else { return [span] }
            if span.image != nil || span.style.contains(.code) {
                var span = span
                span.text = sourceText(span.text)
                return [span]
            }
            return parts(of: span.text).map { part in
                var result = span
                switch part {
                case .text(let text): result.text = text
                case .formula(let formula): (result.text, result.math) = (formula.source, formula.math)
                }
                return result
            }
        }
    }

    /// Formulas on their own line become blocks between the text around them.
    private func split(_ block: MarkdownBlock) -> [MarkdownBlock] {
        guard block.spans.contains(where: { $0.math?.isDisplay == true }) else { return [block] }
        var result: [MarkdownBlock] = []
        var rest = block
        rest.spans = []
        func addText() {
            while let last = rest.spans.last, last.image == nil, last.math == nil {
                let end = last.text.lastIndex { !$0.isWhitespace }
                guard let end else { rest.spans.removeLast(); continue }
                rest.spans[rest.spans.count - 1].text = String(last.text[...end])
                break
            }
            if !rest.spans.isEmpty { result.append(rest) }
            rest.spans = []
        }
        for var span in block.spans {
            if span.math?.isDisplay == true {
                addText()
                let formula = formulas.first { $0.line >= rest.line && $0.source == span.text }
                var math = block
                math.kind = .math
                math.spans = [span]
                math.line = formula?.line ?? rest.line
                result.append(math)
                rest.line = formula?.endLine ?? rest.line
                continue
            }
            if rest.spans.isEmpty, !result.isEmpty, span.image == nil, span.math == nil {
                span.text = String(span.text.drop(while: \.isWhitespace))
                if span.text.isEmpty { continue }
            }
            rest.spans.append(span)
        }
        addText()
        return result
    }

    private enum Part {
        case text(String)
        case formula(Formula)
    }

    private func parts(of text: String) -> [Part] {
        var result: [Part] = []
        var rest = Substring(text)
        while let start = rest.firstIndex(of: Self.tokenStart), let end = rest[start...].firstIndex(of: Self.tokenEnd),
              let index = Int(rest[rest.index(after: start)..<end]), formulas.indices.contains(index) {
            if start > rest.startIndex { result.append(.text(String(rest[..<start]))) }
            result.append(.formula(formulas[index]))
            rest = rest[rest.index(after: end)...]
        }
        if !rest.isEmpty { result.append(.text(String(rest))) }
        return result
    }

    private func sourceText(_ text: String) -> String {
        guard text.contains(Self.tokenStart) else { return text }
        return parts(of: text).map { part in
            switch part {
            case .text(let text): text
            case .formula(let formula): formula.source
            }
        }.joined()
    }

    // MARK: - Finding formulas

    private struct Scanner {
        private(set) var output: [UInt8] = []
        private(set) var formulas: [Formula] = []

        private let bytes: [UInt8]
        private var index = 0
        private var line = 1
        /// Start of the current line's text, after quote and list markers, and how many quotes it is in.
        private var lineStart = 0
        private var contentStart = 0
        private var quoteDepth = 0
        /// Formulas and code spans end within their paragraph.
        private var paragraphEnd = 0
        /// Cached search bounds so broken inputs stay linear.
        private var hasNoCommentEnd = false
        private var noTagEndBefore = 0
        private var noDisplayFormulaBefore = 0
        private var nextBacktickDollar: (end: Int, range: Range<Int>?)?
        private var nextPipe: (end: Int, position: Int?)?
        private var lastTickEnd: (end: Int, positions: [Int: Int])?
        private var linkParenClose: (lineStart: Int, matches: [Int: Int])?
        private var braceMatches: (end: Int, start: Int, matches: [Int: Int])?

        init(_ source: String) {
            bytes = Array(source.utf8)
            output.reserveCapacity(bytes.count)
        }

        private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A }
        private static func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
        private static func isLetter(_ byte: UInt8) -> Bool { (0x61...0x7A).contains(byte | 0x20) }

        private func byte(_ position: Int) -> UInt8? { bytes.indices.contains(position) ? bytes[position] : nil }

        private func isWordCharacter(_ position: Int) -> Bool {
            byte(position).map { Self.isDigit($0) || Self.isLetter($0) } ?? false
        }

        private func count(of byte: UInt8, at position: Int) -> Int {
            bytes[position...].prefix { $0 == byte }.count
        }

        private func endOfLine(_ position: Int) -> Int {
            bytes[position...].firstIndex(of: 0x0A) ?? bytes.count
        }

        private mutating func copy(to end: Int) {
            guard end > index else { return }
            line += bytes[index..<end].count { $0 == 0x0A }
            output += bytes[index..<end]
            index = end
        }

        mutating func scan() {
            startLine()
            while index < bytes.count {
                switch bytes[index] {
                case 0x0A:
                    copy(to: index + 1)
                    startLine()
                case UInt8(ascii: "\\"):
                    copy(to: byte(index + 1) == 0x0A ? index + 1 : min(index + 2, bytes.count))
                case UInt8(ascii: "`"):
                    let ticks = count(of: UInt8(ascii: "`"), at: index)
                    copy(to: endOfCode(from: index + ticks, ticks: ticks) ?? index + ticks)
                case UInt8(ascii: "<"):
                    copy(to: endOfTag() ?? index + 1)
                case UInt8(ascii: "]") where byte(index + 1) == UInt8(ascii: "("):
                    copy(to: endOfLinkAddress() ?? index + 1)
                case UInt8(ascii: ":") where byte(index + 1) == UInt8(ascii: "/") && byte(index + 2) == UInt8(ascii: "/"):
                    copy(to: bytes[index...].firstIndex { Self.isSpace($0) || $0 == UInt8(ascii: "|") || $0 == UInt8(ascii: ")") } ?? bytes.count)
                case UInt8(ascii: "$"):
                    readFormula()
                default:
                    copy(to: index + 1)
                }
            }
        }

        // MARK: Lines

        /// Skips fenced code and finds out where the line's text starts and its paragraph ends.
        private mutating func startLine() {
            while index < bytes.count {
                (lineStart, (contentStart, quoteDepth)) = (index, content(from: index))
                guard let fence = fence(at: contentStart) else { break }
                let depth = quoteDepth
                copy(to: min(endOfLine(index) + 1, bytes.count))
                while index < bytes.count {
                    let (start, lineDepth) = content(from: index, listMarkers: false)
                    // Code in a quote ends with it.
                    if lineDepth < depth { break }
                    let end = endOfLine(index)
                    let length = count(of: fence.byte, at: min(start, bytes.count))
                    let isClosing = length >= fence.length && bytes[(start + length)..<max(end, start + length)].allSatisfy(Self.isSpace)
                    copy(to: min(end + 1, bytes.count))
                    if isClosing { break }
                }
            }
            if index >= paragraphEnd { paragraphEnd = endOfParagraph() }
        }

        private func content(from start: Int, listMarkers: Bool = true) -> (start: Int, quoteDepth: Int) {
            var (position, depth) = (start, 0)
            func isBlank(_ position: Int) -> Bool { position < bytes.count && (bytes[position] == 0x20 || bytes[position] == 0x09) }
            while position < bytes.count {
                if isBlank(position) { position += 1; continue }
                if bytes[position] == UInt8(ascii: ">") { depth += 1; position += 1; continue }
                guard listMarkers else { break }
                if "-*+".utf8.contains(bytes[position]), isBlank(position + 1) { position += 2; continue }
                let digits = bytes[position...].prefix(9).prefix(while: Self.isDigit).count
                let end = position + digits
                guard digits > 0, end < bytes.count, bytes[end] == UInt8(ascii: ".") || bytes[end] == UInt8(ascii: ")"), isBlank(end + 1) else { break }
                position = end + 2
            }
            return (position, depth)
        }

        private func fence(at position: Int) -> (byte: UInt8, length: Int)? {
            guard let byte = byte(position), byte == UInt8(ascii: "`") || byte == UInt8(ascii: "~") else { return nil }
            let length = count(of: byte, at: position)
            guard length >= 3 else { return nil }
            if byte == UInt8(ascii: "`"), bytes[(position + length)..<endOfLine(position)].contains(byte) { return nil }
            return (byte, length)
        }

        private func endOfParagraph() -> Int {
            var end = endOfLine(index)
            while end < bytes.count {
                let (start, _) = content(from: end + 1, listMarkers: false)
                guard let first = byte(start), first != 0x0A, fence(at: start) == nil else { return end }
                end = endOfLine(start)
            }
            return end
        }

        // MARK: What isn't math

        private mutating func endOfCode(from start: Int, ticks: Int) -> Int? {
            if let cached = lastTickEnd, cached.end == paragraphEnd, (cached.positions[ticks] ?? -1) < start {
                return nil
            }
            var position = start
            while position < paragraphEnd {
                guard bytes[position] == UInt8(ascii: "`") else { position += 1; continue }
                let length = count(of: UInt8(ascii: "`"), at: position)
                position += length
                if length == ticks { return position }
            }
            if lastTickEnd?.end != paragraphEnd {
                var positions: [Int: Int] = [:]
                var p = start
                while p < paragraphEnd {
                    guard bytes[p] == UInt8(ascii: "`") else { p += 1; continue }
                    let length = count(of: UInt8(ascii: "`"), at: p)
                    positions[length] = p
                    p += length
                }
                lastTickEnd = (paragraphEnd, positions)
            }
            return nil
        }

        private mutating func endOfTag() -> Int? {
            guard let next = byte(index + 1), Self.isLetter(next) || next == UInt8(ascii: "/") || next == UInt8(ascii: "!") else { return nil }
            if bytes[index...].starts(with: "<!--".utf8) {
                guard !hasNoCommentEnd else { return nil }
                if let end = bytes[index...].firstRange(of: Array("-->".utf8))?.upperBound { return end }
                hasNoCommentEnd = true
                return nil
            }
            guard paragraphEnd > noTagEndBefore else { return nil }
            if let end = bytes[index..<max(index, paragraphEnd)].firstIndex(of: UInt8(ascii: ">")).map({ $0 + 1 }) { return end }
            noTagEndBefore = paragraphEnd
            return nil
        }

        private mutating func endOfLinkAddress() -> Int? {
            if linkParenClose?.lineStart != lineStart {
                let end = endOfLine(index)
                var stack: [Int] = []
                var matches: [Int: Int] = [:]
                for position in (index + 1)..<end {
                    if bytes[position] == UInt8(ascii: "(") {
                        stack.append(position)
                    } else if bytes[position] == UInt8(ascii: ")"), let open = stack.popLast() {
                        matches[open] = position + 1
                    }
                }
                linkParenClose = (lineStart, matches)
            }
            return linkParenClose?.matches[index + 1]
        }

        // MARK: Formulas

        private mutating func readFormula() {
            let dollar = UInt8(ascii: "$")
            let dollars = count(of: dollar, at: index)
            guard dollars <= 2, index == 0 || !isWordCharacter(index - 1) else { return copy(to: index + dollars) }
            let isInTable = byte(contentStart) == UInt8(ascii: "|")
            let start = index + dollars
            let found: (content: Range<Int>, end: Int)? = if dollars == 2 {
                endOfDisplayFormula(from: start).map { (start..<$0, $0 + 2) }
            } else if byte(start) == UInt8(ascii: "`") {
                findBacktickDollar(from: start).map { (start + 1..<max(start + 1, $0.lowerBound), $0.upperBound) }
            } else {
                endOfInlineFormula(from: start).map { (start..<$0, $0 + 1) }
            }
            guard let found, !bytes[found.content].allSatisfy(Self.isSpace), !isInTable || !hasCellBorder(found.content) else {
                return copy(to: index + dollars)
            }

            let lines = bytes[found.content].split(separator: 0x0A, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            var latex = lines.enumerated().map { $0.offset == 0 ? $0.element : withoutQuoteMarkers($0.element) }.joined(separator: "\n")
            if isInTable { latex.replace("\\|", with: "|") }
            let formula = Formula(
                source: (dollars == 2 ? "$$" : "$") + latex + (dollars == 2 ? "$$" : "$"),
                math: MarkdownMath(latex: latex.trimmingCharacters(in: .whitespacesAndNewlines), isDisplay: dollars == 2),
                line: line,
                endLine: line + lines.count - 1
            )
            let token = Array("\(MarkdownMathReader.tokenStart)\(formulas.count)\(MarkdownMathReader.tokenEnd)".utf8)
            formulas.append(formula)

            // The line breaks stay, so that lines below keep their number.
            let breaks = Array(repeating: [0x0A] + quotePrefix, count: lines.count - 1).flatMap { $0 }
            // A line break is a space, so it goes where one is already.
            output += dollars == 1 && index > contentStart ? breaks + token : token + breaks
            line = formula.endLine
            index = found.end
        }

        private mutating func findBacktickDollar(from start: Int) -> Range<Int>? {
            if let cached = nextBacktickDollar, cached.end == paragraphEnd {
                guard let range = cached.range else { return nil }
                if range.lowerBound >= start { return range }
            }
            let range = bytes[start..<max(start, paragraphEnd)].firstRange(of: Array("`$".utf8))
            nextBacktickDollar = (paragraphEnd, range)
            return range
        }

        private mutating func endOfDisplayFormula(from start: Int) -> Int? {
            guard paragraphEnd > noDisplayFormulaBefore else { return nil }
            var position = start
            while position + 1 < paragraphEnd {
                if bytes[position] == UInt8(ascii: "\\") { position += 2; continue }
                if bytes[position] == UInt8(ascii: "$"), bytes[position + 1] == UInt8(ascii: "$") { return position }
                position += 1
            }
            noDisplayFormulaBefore = paragraphEnd
            return nil
        }

        /// The first dollar sign has to end the formula; otherwise the one before was just that.
        private mutating func endOfInlineFormula(from start: Int) -> Int? {
            guard let first = byte(start), !Self.isSpace(first) else { return nil }
            var position = start
            while position < paragraphEnd {
                switch bytes[position] {
                case UInt8(ascii: "\\"): position += 1
                case UInt8(ascii: "`"): return nil
                case UInt8(ascii: "{"):
                    guard let close = matchingBrace(at: position) else { return nil }
                    position = close
                case 0x0A:
                    // The next list item, heading or table row is another block.
                    let next = content(from: position + 1, listMarkers: false).start
                    let text = content(from: position + 1).start
                    if text != next || byte(next) == UInt8(ascii: "|") || byte(next) == UInt8(ascii: "#") { return nil }
                case UInt8(ascii: "$"):
                    let isEnd = !Self.isSpace(bytes[position - 1]) && !isWordCharacter(position + 1) && byte(position + 1) != UInt8(ascii: "$")
                    return isEnd ? position : nil
                default: break
                }
                position += 1
            }
            return nil
        }

        private mutating func matchingBrace(at position: Int) -> Int? {
            if braceMatches == nil || braceMatches!.end != paragraphEnd || position < braceMatches!.start {
                var stack: [Int] = []
                var matches: [Int: Int] = [:]
                var p = position
                while p < paragraphEnd {
                    switch bytes[p] {
                    case UInt8(ascii: "\\"): p += 1
                    case UInt8(ascii: "`"): stack.removeAll()
                    case 0x0A:
                        let next = content(from: p + 1, listMarkers: false).start
                        let text = content(from: p + 1).start
                        if text != next || byte(next) == UInt8(ascii: "|") || byte(next) == UInt8(ascii: "#") {
                            stack.removeAll()
                        }
                    case UInt8(ascii: "{"): stack.append(p)
                    case UInt8(ascii: "}"):
                        if let open = stack.popLast() { matches[open] = p }
                    default: break
                    }
                    p += 1
                }
                braceMatches = (paragraphEnd, position, matches)
            }
            return braceMatches?.matches[position]
        }

        private mutating func hasCellBorder(_ range: Range<Int>) -> Bool {
            if let cached = nextPipe, cached.end == paragraphEnd {
                guard let pos = cached.position else { return false }
                if pos >= range.lowerBound { return pos < range.upperBound }
            }
            var found: Int?
            var p = range.lowerBound
            while p < paragraphEnd {
                if bytes[p] == UInt8(ascii: "|"), p == 0 || bytes[p - 1] != UInt8(ascii: "\\") {
                    found = p
                    break
                }
                p += 1
            }
            nextPipe = (paragraphEnd, found)
            return found.map { $0 < range.upperBound } ?? false
        }

        private func withoutQuoteMarkers(_ line: String) -> String {
            var rest = Substring(line)
            for _ in 0..<quoteDepth {
                let text = rest.drop { $0 == " " || $0 == "\t" }
                guard text.first == ">" else { break }
                rest = text.dropFirst()
            }
            return String(rest)
        }

        /// The quote markers of the current line, for a line that goes on in the same quotes.
        private var quotePrefix: [UInt8] {
            guard quoteDepth > 0, let end = bytes[lineStart..<contentStart].lastIndex(of: UInt8(ascii: ">")) else { return [] }
            return bytes[lineStart...end].map { $0 == UInt8(ascii: ">") ? $0 : 0x20 }
        }
    }
}
