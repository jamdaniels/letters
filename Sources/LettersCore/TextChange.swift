import Foundation

/// What differs between two versions of a text (UTF-16).
public struct TextChange: Equatable, Sendable {
    /// From the first to the last difference in the old text.
    public let old: NSRange
    /// What replaces it in the new text.
    public let new: NSRange
    /// The changed parts within that, in order.
    private let parts: [Part]

    private struct Part: Equatable {
        var old: NSRange
        var new: NSRange
    }

    /// Comparing lines gets slow if there are many and all differ.
    private static let maxLines = 4000

    public init(from oldText: String, to newText: String) {
        let (oldUnits, newUnits) = (Array(oldText.utf16), Array(newText.utf16))
        let shorter = min(oldUnits.count, newUnits.count)
        var start = 0
        while start < shorter, oldUnits[start] == newUnits[start] { start += 1 }
        // Never between the two halves of a character.
        if start > 0, UTF16.isLeadSurrogate(oldUnits[start - 1]) { start -= 1 }
        var end = 0
        while end < shorter - start, oldUnits[oldUnits.count - 1 - end] == newUnits[newUnits.count - 1 - end] { end += 1 }
        if end > 0, UTF16.isTrailSurrogate(oldUnits[oldUnits.count - end]) { end -= 1 }
        old = NSRange(location: start, length: oldUnits.count - start - end)
        new = NSRange(location: start, length: newUnits.count - start - end)

        let oldLines = oldUnits[start..<(oldUnits.count - end)].split(separator: 0x0A, omittingEmptySubsequences: false)
        let newLines = newUnits[start..<(newUnits.count - end)].split(separator: 0x0A, omittingEmptySubsequences: false)
        guard oldLines.count > 1, newLines.count > 1, oldLines.count + newLines.count <= Self.maxLines else {
            parts = [Part(old: old, new: new)]
            return
        }
        parts = Self.parts(from: oldLines, to: newLines)
    }

    private static func parts(from old: [ArraySlice<UInt16>], to new: [ArraySlice<UInt16>]) -> [Part] {
        let difference = new.difference(from: old)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var parts: [Part] = []
        var (i, j) = (0, 0)
        while i < old.count || j < new.count {
            let (firstOld, firstNew) = (i, j)
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            if i > firstOld || j > firstNew {
                parts.append(Part(old: range(of: firstOld..<i, in: old), new: range(of: firstNew..<j, in: new)))
            }
            i += 1
            j += 1
        }
        return parts
    }

    /// Characters of some lines, with their line breaks.
    private static func range(of lines: Range<Int>, in all: [ArraySlice<UInt16>]) -> NSRange {
        func start(_ line: Int) -> Int { line < all.count ? all[line].startIndex : all[all.count - 1].endIndex }
        return NSRange(location: start(lines.lowerBound), length: start(lines.upperBound) - start(lines.lowerBound))
    }

    /// Where a place in the old text is in the new one.
    public func map(_ location: Int) -> Int {
        var moved = location
        for part in parts {
            // Text inserted right at a place goes after it, except whole lines before its line.
            if location < part.old.location || (location == part.old.location && (part.old.length > 0 || parts.count == 1)) { break }
            if location < NSMaxRange(part.old) { return min(part.new.location + location - part.old.location, NSMaxRange(part.new)) }
            moved = location + NSMaxRange(part.new) - NSMaxRange(part.old)
        }
        return moved
    }

    public func map(_ range: NSRange) -> NSRange {
        let start = map(range.location)
        return NSRange(location: start, length: max(0, map(NSMaxRange(range)) - start))
    }
}
