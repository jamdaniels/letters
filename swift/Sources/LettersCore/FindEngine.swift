import Foundation

public struct FindResult: Equatable, Sendable {
    public let query: String
    public let matches: [NSRange]
    public let activeIndex: Int?

    public init(query: String, matches: [NSRange], activeIndex: Int?) {
        self.query = query
        self.matches = matches
        self.activeIndex = activeIndex
    }

    public static let empty = FindResult(query: "", matches: [], activeIndex: nil)

    public var activeRange: NSRange? {
        guard let activeIndex, matches.indices.contains(activeIndex) else { return nil }
        return matches[activeIndex]
    }

    /// Indices of the matches overlapping `range`. Matches are in text order, so a binary search finds the first.
    public func matchIndices(overlapping range: NSRange) -> Range<Int> {
        var low = 0
        var high = matches.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(matches[middle]) <= range.location { low = middle + 1 } else { high = middle }
        }
        let end = matches[low...].firstIndex { $0.location >= NSMaxRange(range) } ?? matches.count
        return low..<end
    }

    public var counterLabel: String {
        if query.isEmpty { return "" }
        if matches.isEmpty { return "0 matches" }
        return "\((activeIndex ?? 0) + 1) / \(matches.count)"
    }
}

public enum FindEngine {
    /// Non-overlapping, case-insensitive UTF-16 ranges of `query` in `text`.
    public static func findMatches(in text: String, query: String) -> [NSRange] {
        guard !query.isEmpty, !text.isEmpty else { return [] }
        let nsText = text as NSString
        let totalLength = nsText.length
        var results: [NSRange] = []
        var searchLocation = 0
        while searchLocation < totalLength {
            let found = nsText.range(
                of: query,
                options: .caseInsensitive,
                range: NSRange(location: searchLocation, length: totalLength - searchLocation)
            )
            if found.location == NSNotFound || found.length == 0 { break }
            results.append(found)
            searchLocation = NSMaxRange(found)
        }
        return results
    }

    /// Searches `text` and activates the first match at or after `preferredCaretLocation` (wrapping to the first).
    public static func search(in text: String, query: String, preferredCaretLocation: Int = 0) -> FindResult {
        guard !query.isEmpty else { return .empty }
        let matches = findMatches(in: text, query: query)
        guard !matches.isEmpty else { return FindResult(query: query, matches: [], activeIndex: nil) }
        let initial = matches.firstIndex { $0.location >= preferredCaretLocation } ?? 0
        return FindResult(query: query, matches: matches, activeIndex: initial)
    }

    /// Steps forward or backward through the matches with wrap-around.
    public static func step(result: FindResult, forward: Bool) -> FindResult {
        let count = result.matches.count
        guard count > 0 else { return result }
        let next = result.activeIndex.map { forward ? ($0 + 1) % count : ($0 - 1 + count) % count }
            ?? (forward ? 0 : count - 1)
        return FindResult(query: result.query, matches: result.matches, activeIndex: next)
    }
}
