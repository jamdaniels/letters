import Foundation

public struct TextStats: Equatable, Sendable {
    public let words: Int

    public init(words: Int) {
        self.words = words
    }

    /// Counts whitespace-separated words. Runs on every edit, so it scans UTF-16 chunks: editor text is a bridged
    /// `NSString`, whose Unicode scalars are slow to iterate. All whitespace is in the BMP, so surrogates never match.
    public static func compute(for text: String) -> TextStats {
        let string = text as NSString
        let length = string.length
        var words = 0
        var inWord = false
        withUnsafeTemporaryAllocation(of: unichar.self, capacity: min(length, 4096)) { buffer in
            var location = 0
            while location < length, let base = buffer.baseAddress {
                let count = min(buffer.count, length - location)
                string.getCharacters(base, range: NSRange(location: location, length: count))
                for unit in buffer.prefix(count) {
                    if isWhitespace(unit) {
                        inWord = false
                    } else if !inWord {
                        words += 1
                        inWord = true
                    }
                }
                location += count
            }
        }
        return TextStats(words: words)
    }

    private static func isWhitespace(_ unit: unichar) -> Bool {
        if unit < 0x80 { return unit == 0x20 || (0x09...0x0D).contains(unit) }
        return Unicode.Scalar(unit)?.properties.isWhitespace == true
    }
}
