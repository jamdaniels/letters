import Foundation

/// Edits of Markdown source: bold, italic, links, and lists that continue on Return. Ranges are UTF-16.
public enum MarkdownEditing {
    /// One replacement and the selection after it.
    public struct Edit: Equatable, Sendable {
        public let range: NSRange
        public let replacement: String
        public let selection: NSRange
    }

    public enum Style: Sendable {
        case bold, italic

        fileprivate var mark: String { self == .bold ? "**" : "*" }
    }

    // MARK: - Bold and italic

    /// Adds the style to the selection or the word at the caret, or removes it if all of that has it. Without a word, the
    /// caret ends up between new marks. Nil if there is nothing to change.
    public static func toggling(_ style: Style, in string: String, selection: NSRange) -> Edit? {
        let text = string as NSString
        let targets = selection.length == 0 ? [word(at: selection.location, in: text) ?? selection] : lines(of: selection, in: text)
        // Styles end with their paragraph.
        var paragraph = NSRange(location: 0, length: 0)
        var spans: [InlineSpan] = []
        let parts = targets.map { target in
            if !paragraph.contains(target) {
                paragraph = self.paragraph(around: target, in: text)
                spans = InlineSpan.all(in: text, range: paragraph)
            }
            return (target: target, spans: spans, enclosing: spans.last { $0.style == style && $0.contains(target) })
        }
        if let part = parts.first, part.target.length == 0, part.enclosing == nil {
            return togglingEmptyMarks(style, in: text, at: selection.location)
        }

        var changes: [Change] = []
        func removeMarks(of span: InlineSpan) {
            changes.append(Change(range: NSRange(location: span.range.location, length: span.markLength)))
            changes.append(Change(range: NSRange(location: NSMaxRange(span.range) - span.markLength, length: span.markLength)))
        }
        if parts.allSatisfy({ $0.enclosing != nil }) {
            Set(parts.compactMap(\.enclosing)).forEach(removeMarks)
        } else {
            var done: Set<NSRange> = []
            for part in parts where part.enclosing == nil {
                let target = expanded(part.target, toFit: part.spans, style: style)
                guard done.insert(target).inserted else { continue }
                part.spans.filter { $0.style == style && target.contains($0.range) }.forEach(removeMarks)
                changes.append(Change(range: NSRange(location: target.location, length: 0), insertion: style.mark))
                changes.append(Change(range: NSRange(location: NSMaxRange(target), length: 0), insertion: style.mark, isClosing: true))
            }
        }
        return edit(changes, in: text, selection: selection)
    }

    private static func togglingEmptyMarks(_ style: Style, in text: NSString, at caret: Int) -> Edit {
        let asterisk = unichar(UInt8(ascii: "*"))
        var count = 0
        while caret - count > 0, caret + count < text.length, text.character(at: caret - count - 1) == asterisk, text.character(at: caret + count) == asterisk { count += 1 }
        let length = style.mark.utf16.count
        if style == .bold ? count >= 2 : count % 2 == 1 {
            return Edit(range: NSRange(location: caret - length, length: length * 2), replacement: "", selection: NSRange(location: caret - length, length: 0))
        }
        return Edit(range: NSRange(location: caret, length: 0), replacement: style.mark + style.mark, selection: NSRange(location: caret + length, length: 0))
    }

    /// Takes in spans that new marks would cut, and those of the same style, to become one.
    private static func expanded(_ target: NSRange, toFit spans: [InlineSpan], style: Style? = nil) -> NSRange {
        var target = target
        while let span = spans.first(where: { span in
            guard !target.contains(span.range), span.range.location <= NSMaxRange(target), target.location <= NSMaxRange(span.range) else { return false }
            if let style, span.style == style { return true }
            return NSIntersectionRange(span.range, target).length > 0 && (span.style == nil || !span.contains(target))
        }) {
            target = NSUnionRange(target, span.range)
        }
        return target
    }

    // MARK: - Links

    /// Makes the selection or the word at the caret a link, or removes the link there. The caret ends up where the address
    /// goes, or the text if that is missing. Nil if there is nothing to change.
    public static func togglingLink(in string: String, selection: NSRange) -> Edit? {
        let text = string as NSString
        let line = contentRange(ofLineAt: selection.location, in: text)
        guard NSMaxRange(selection) <= NSMaxRange(line) else { return nil }

        let spans = InlineSpan.all(in: text, range: line)
        let link = linkPattern.matches(in: string, range: line).first { match in
            // A caret next to the link is not in it.
            match.range.contains(selection) && (selection.length > 0 || (match.range.location < selection.location && selection.location < NSMaxRange(match.range)))
                && !spans.contains { $0.style == nil && $0.range.contains(match.range) }
        }
        if let match = link {
            let label = match.range(at: 1)
            let marks = [
                Change(range: NSRange(location: match.range.location, length: 1)),
                Change(range: NSRange(location: NSMaxRange(label), length: NSMaxRange(match.range) - NSMaxRange(label))),
            ]
            return edit(marks, in: text, selection: selection)
        }

        let addresses = (addressDetector?.matches(in: string, range: line) ?? []).map(\.range).filter { text.substring(with: $0).lowercased().hasPrefix("http") }
        var target: NSRange
        if selection.length == 0 {
            target = addresses.first { $0.contains(selection) } ?? word(at: selection.location, in: text) ?? selection
        } else {
            target = trimmed(selection, in: text)
            guard target.length > 0 else { return nil }
        }
        let isAddress = addresses.contains(target)
        if target.length > 0, !isAddress { target = expanded(target, toFit: spans) }
        let label = text.substring(with: target)
        let replacement = isAddress ? "[](\(label))" : "[\(label)]()"
        let caret = target.length == 0 || isAddress ? 1 : target.length + 3
        return Edit(range: target, replacement: replacement, selection: NSRange(location: target.location + caret, length: 0))
    }

    /// A link, but not an image.
    private static let linkPattern = regex(#"(?<![!\\])\[([^\[\]]*)\]\((?:[^()\n]|\([^()\n]*\))*\)"#)
    private static let addressDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    // MARK: - Tasks

    /// Checks or unchecks the task on a line, from 1, and leaves everything else as it is. Nil if there is none.
    public static func togglingTask(onLine line: Int, in string: String) -> String? {
        let text = string as NSString
        let starts = LineIndex.starts(in: string)
        guard starts.indices.contains(line - 1) else { return nil }
        guard let match = itemPattern.firstMatch(in: string, range: contentRange(ofLineAt: starts[line - 1], in: text)),
              match.range(at: 3).location != NSNotFound, match.range(at: 7).location != NSNotFound
        else { return nil }
        let mark = NSRange(location: match.range(at: 7).location + 1, length: 1)
        return text.replacingCharacters(in: mark, with: text.substring(with: mark) == " " ? "x" : " ")
    }

    // MARK: - Lists

    /// What Return does in a list or quote: starts the next item, or ends the list if the item is empty. Nil elsewhere.
    public static func insertingNewline(_ lineBreak: String, in string: String, selection: NSRange) -> Edit? {
        let text = string as NSString
        let line = contentRange(ofLineAt: selection.location, in: text)
        guard rulePattern.firstMatch(in: string, range: line) == nil,
              let match = itemPattern.firstMatch(in: string, range: line), selection.location >= NSMaxRange(match.range)
        else { return nil }
        func part(_ group: Int) -> String {
            let range = match.range(at: group)
            return range.location == NSNotFound ? "" : text.substring(with: range)
        }
        let (quote, indentation, bullet, number, space, box) = (part(1), part(2), part(3), part(4), part(6), part(7))
        let isItem = !bullet.isEmpty || !number.isEmpty
        guard isItem || !quote.isEmpty else { return nil }

        let rest = NSRange(location: NSMaxRange(match.range), length: NSMaxRange(line) - NSMaxRange(match.range))
        if selection.length == 0, trimmed(rest, in: text).length == 0 {
            // A list in a quote ends before the quote does.
            let kept = isItem ? quote : ""
            return Edit(range: line, replacement: kept, selection: NSRange(location: line.location + kept.utf16.count, length: 0))
        }
        let marker = Int(number).map { "\($0 + 1)" + part(5) } ?? bullet
        let next = lineBreak + quote + indentation + marker + space + (box.isEmpty ? "" : "[ ] ")
        return Edit(range: selection, replacement: next, selection: NSRange(location: selection.location + next.utf16.count, length: 0))
    }

    /// What Tab and Shift-Tab do in a list: moves the item, with everything below it, one level in or out. An item can only
    /// be one level deeper than the one above it, otherwise nothing changes. Nil outside a list.
    public static func movingItem(deeper: Bool, in string: String, selection: NSRange) -> Edit? {
        let text = string as NSString
        guard let item = ListItem(at: selection.location, in: text) else { return nil }
        let unchanged = Edit(range: NSRange(location: selection.location, length: 0), replacement: "", selection: selection)

        // From the nearest item above up to the one that decides where this one goes.
        var deeperItems: [ListItem] = []
        var target: ListItem?
        var location = item.line.location
        while location > 0, target == nil {
            let line = contentRange(ofLineAt: location - 1, in: text)
            location = line.location
            if let other = ListItem(at: line.location, in: text) {
                guard other.quote == item.quote else { break }
                if other.column < item.column || (deeper && other.column == item.column) { target = other } else { deeperItems.append(other) }
            } else if text.rangeOfCharacter(from: visible, range: line).location == line.location {
                // Text without indentation ends the list.
                break
            }
        }

        let indentation: String
        let sibling: ListItem?
        if deeper {
            guard let target, item.column < target.contentColumn else { return unchanged }
            // The items already below the one above, or else a new list there.
            let first = deeperItems.last { $0.column >= target.contentColumn }
            sibling = first.flatMap { first in deeperItems.first { $0.column == first.column } }
            let usesTabs = CodeIndentation(of: string, fallback: " ").unit == "\t"
            indentation = sibling?.indentation ?? target.indentation + (usesTabs ? "\t" : String(repeating: " ", count: target.contentColumn - target.column))
        } else {
            guard item.column > 0 else { return unchanged }
            sibling = target
            indentation = target?.indentation ?? ""
        }
        let marker = sibling?.nextMarker ?? item.firstMarker

        var changes = [
            Change(range: item.indentationRange, insertion: indentation),
            Change(range: item.markerRange, insertion: marker),
        ]
        // What belongs to the item has to stay below its text.
        let widened = String(repeating: " ", count: max(0, marker.utf16.count - item.markerRange.length))
        var next = NSMaxRange(text.lineRange(for: item.line))
        while next < text.length {
            let line = contentRange(ofLineAt: next, in: text)
            next = NSMaxRange(text.lineRange(for: line))
            guard trimmed(line, in: text).length > 0 else { continue }
            guard let match = itemPattern.firstMatch(in: string, range: line), ListItem.quote(text.substring(with: match.range(at: 1))) == item.quote else { break }
            let old = match.range(at: 2)
            let isSelected = line.location < NSMaxRange(selection)
            guard isSelected || ListItem.column(text.substring(with: old)) > item.column else { break }
            guard old.length >= item.indentationRange.length else { continue }
            changes.append(Change(range: NSRange(location: old.location, length: item.indentationRange.length), insertion: indentation + (isSelected ? "" : widened)))
        }
        return edit(changes, in: text, selection: selection)
    }

    private struct ListItem {
        let line: NSRange
        let quote: String
        let indentation: String
        let indentationRange: NSRange
        let markerRange: NSRange
        private let marker: String

        init?(at location: Int, in text: NSString) {
            line = contentRange(ofLineAt: location, in: text)
            guard rulePattern.firstMatch(in: text as String, range: line) == nil,
                  let match = itemPattern.firstMatch(in: text as String, range: line), match.range(at: 6).location != NSNotFound
            else { return nil }
            quote = Self.quote(text.substring(with: match.range(at: 1)))
            indentationRange = match.range(at: 2)
            indentation = text.substring(with: indentationRange)
            markerRange = NSRange(location: NSMaxRange(indentationRange), length: match.range(at: 6).location - NSMaxRange(indentationRange))
            marker = text.substring(with: markerRange)
        }

        var column: Int { Self.column(indentation) }
        /// Where the text starts, which is where nested items do.
        var contentColumn: Int { column + marker.utf16.count + 1 }
        var nextMarker: String { Int(marker.dropLast()).map { "\($0 + 1)\(marker.suffix(1))" } ?? marker }
        var firstMarker: String { Int(marker.dropLast()) == nil ? marker : "1\(marker.suffix(1))" }

        static func quote(_ marks: String) -> String { marks.filter { $0 == ">" } }
        static func column(_ indentation: String) -> Int { indentation.reduce(0) { $1 == "\t" ? $0 + 4 - $0 % 4 : $0 + 1 } }
    }

    /// Quote marks, indentation, bullet or number with its delimiter, space, and task box.
    private static let itemPattern = regex(#"^((?:[ \t]*>[ \t]?)*)([ \t]*)(?:(?:([-*+])|(\d{1,9})([.)]))([ \t]+)(\[[ xX]\][ \t]+)?)?"#)
    private static let rulePattern = regex(#"^[ \t]*([-*])(?:[ \t]*\1){2,}[ \t]*$"#)
    private static let headingPattern = regex(#"^#{1,6}[ \t]+"#)

    // MARK: - Parts of the text

    private static func regex(_ pattern: String) -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: pattern) } catch { preconditionFailure("\(error)") }
    }

    private static func contentRange(ofLineAt location: Int, in text: NSString) -> NSRange {
        var (start, end) = (0, 0)
        text.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: location, length: 0))
        return NSRange(location: start, length: end - start)
    }

    private static let visible = CharacterSet.whitespacesAndNewlines.inverted

    private static func trimmed(_ range: NSRange, in text: NSString) -> NSRange {
        let first = text.rangeOfCharacter(from: visible, range: range)
        guard first.location != NSNotFound else { return NSRange(location: range.location, length: 0) }
        return NSUnionRange(first, text.rangeOfCharacter(from: visible, options: .backwards, range: range))
    }

    /// The word around or next to the caret.
    private static func word(at caret: Int, in text: NSString) -> NSRange? {
        var word: NSRange?
        text.enumerateSubstrings(in: contentRange(ofLineAt: caret, in: text), options: [.byWords, .substringNotRequired]) { _, range, _, stop in
            if range.location <= caret, caret <= NSMaxRange(range) { word = range }
            if NSMaxRange(range) > caret { stop.pointee = true }
        }
        return word
    }

    /// The selected part of each line, without list, quote and heading marks, which have to stay in front.
    private static func lines(of selection: NSRange, in text: NSString) -> [NSRange] {
        var lines: [NSRange] = []
        var location = selection.location
        while location < NSMaxRange(selection) {
            let content = contentRange(ofLineAt: location, in: text)
            var start = content.location
            for pattern in [itemPattern, headingPattern] {
                let rest = NSRange(location: start, length: NSMaxRange(content) - start)
                if let match = pattern.firstMatch(in: text as String, range: rest) { start = NSMaxRange(match.range) }
            }
            let line = trimmed(NSIntersectionRange(selection, NSRange(location: start, length: NSMaxRange(content) - start)), in: text)
            if line.length > 0 { lines.append(line) }
            location = NSMaxRange(text.lineRange(for: content))
        }
        return lines
    }

    /// The lines around the range that a style can span: up to an empty line or the next list item.
    private static func paragraph(around range: NSRange, in text: NSString) -> NSRange {
        func isEmpty(_ line: NSRange) -> Bool { text.rangeOfCharacter(from: visible, range: line).location == NSNotFound }
        func isItem(_ line: NSRange) -> Bool {
            guard let match = itemPattern.firstMatch(in: text as String, range: line) else { return false }
            return match.range(at: 6).location != NSNotFound
        }
        var range = text.lineRange(for: range)
        var first = text.lineRange(for: NSRange(location: range.location, length: 0))
        while first.location > 0, !isItem(first) {
            first = text.lineRange(for: NSRange(location: first.location - 1, length: 0))
            if isEmpty(first) { break }
            range = NSUnionRange(first, range)
        }
        while NSMaxRange(range) < text.length {
            let line = text.lineRange(for: NSRange(location: NSMaxRange(range), length: 0))
            if isEmpty(line) || isItem(line) { break }
            range = NSUnionRange(range, line)
        }
        return range
    }

    // MARK: - Changes

    private struct Change {
        var range: NSRange
        var insertion = ""
        /// Stays behind a caret at its place.
        var isClosing = false
    }

    /// Combines the changes, so that they are undone in one step.
    private static func edit(_ changes: [Change], in text: NSString, selection: NSRange) -> Edit? {
        let changes = changes.sorted { ($0.range.location, $0.range.length) < ($1.range.location, $1.range.length) }
        guard let first = changes.first, let last = changes.last else { return nil }
        let range = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        var replacement = ""
        var end = range.location
        for change in changes {
            replacement += text.substring(with: NSRange(location: end, length: change.range.location - end)) + change.insertion
            end = NSMaxRange(change.range)
        }
        func moved(_ location: Int) -> Int {
            changes.reduce(location) { result, change in
                let start = change.range.location
                let isBefore = change.isClosing ? start < location : start <= location
                return result - max(0, min(location - start, change.range.length)) + (isBefore ? change.insertion.utf16.count : 0)
            }
        }
        let start = moved(selection.location)
        return Edit(range: range, replacement: replacement, selection: NSRange(location: start, length: moved(NSMaxRange(selection)) - start))
    }
}

/// Bold, italic or code with its marks, found by the rules of CommonMark.
private struct InlineSpan: Hashable {
    /// With the marks.
    var range: NSRange
    var markLength: Int
    /// Nil for code.
    var style: MarkdownEditing.Style?

    func contains(_ other: NSRange) -> Bool { range.contains(other) && (other.length > 0 || isInside(other.location)) }

    private func isInside(_ caret: Int) -> Bool { range.location + markLength <= caret && caret <= NSMaxRange(range) - markLength }

    private struct Opener {
        var mark: unichar
        var location: Int
        var count: Int
        var total: Int
        var canClose: Bool
    }

    /// From the inside out.
    static func all(in text: NSString, range: NSRange) -> [InlineSpan] {
        var characters = [unichar](repeating: 0, count: range.length)
        text.getCharacters(&characters, range: range)
        let (asterisk, underscore, backtick, backslash) = (unichar(0x2A), unichar(0x5F), unichar(0x60), unichar(0x5C))
        func isSpace(_ index: Int) -> Bool {
            guard characters.indices.contains(index) else { return true }
            return Unicode.Scalar(characters[index]).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
        }
        func isPunctuation(_ index: Int) -> Bool {
            guard characters.indices.contains(index), let scalar = Unicode.Scalar(characters[index]) else { return false }
            return CharacterSet.punctuationCharacters.contains(scalar) || (scalar.isASCII && CharacterSet.symbols.contains(scalar))
        }
        func runEnd(_ start: Int) -> Int { characters[start...].firstIndex { $0 != characters[start] } ?? characters.count }

        var spans: [InlineSpan] = []
        var openers: [Opener] = []
        var index = 0
        while index < characters.count {
            let character = characters[index]
            var end = runEnd(index)
            switch character {
            case backslash:
                end = index + 2
            case backtick:
                var next = end
                while let start = characters[next...].firstIndex(of: backtick) {
                    next = runEnd(start)
                    guard next - start == end - index else { continue }
                    spans.append(InlineSpan(range: NSRange(location: range.location + index, length: next - index), markLength: end - index))
                    end = next
                    break
                }
            case asterisk, underscore:
                let opensLeft = !isSpace(end) && (!isPunctuation(end) || isSpace(index - 1) || isPunctuation(index - 1))
                let closesRight = !isSpace(index - 1) && (!isPunctuation(index - 1) || isSpace(end) || isPunctuation(end))
                let canOpen = opensLeft && (character == asterisk || !closesRight || isPunctuation(index - 1))
                let canClose = closesRight && (character == asterisk || !opensLeft || isPunctuation(end))
                let total = end - index
                while canClose, index < end, let match = openers.lastIndex(where: {
                    $0.mark == character && (!($0.canClose || canOpen) || ($0.total + total) % 3 != 0 || ($0.total % 3 == 0 && total % 3 == 0))
                }) {
                    let length = min(2, openers[match].count, end - index)
                    openers[match].count -= length
                    let start = openers[match].location + openers[match].count
                    spans.append(InlineSpan(range: NSRange(location: range.location + start, length: index + length - start), markLength: length, style: length == 2 ? .bold : .italic))
                    index += length
                    openers.removeSubrange((openers[match].count == 0 ? match : match + 1)...)
                }
                if canOpen, index < end { openers.append(Opener(mark: character, location: index, count: end - index, total: total, canClose: canClose)) }
            case 0x0A where end - index > 1 || characters[end...].first(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) == 0x0A:
                openers = []
            default: break
            }
            index = end
        }
        return spans
    }
}

extension NSRange {
    fileprivate func contains(_ other: NSRange) -> Bool { location <= other.location && NSMaxRange(other) <= NSMaxRange(self) }
}
