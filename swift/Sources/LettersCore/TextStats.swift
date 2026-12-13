import Foundation

public struct TextStats: Equatable, Sendable {
    public let words: Int
    public let characters: Int

    public init(words: Int, characters: Int) {
        self.words = words
        self.characters = characters
    }

    public static func compute(for text: String) -> TextStats {
        var words = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace {
                inWord = false
            } else if !inWord {
                words += 1
                inWord = true
            }
        }
        return TextStats(words: words, characters: text.count)
    }
}
