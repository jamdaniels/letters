import Foundation

/// Lines of a text by where they start (UTF-16).
public enum LineIndex {
    /// Breaks are LF, CRLF and CR. An empty text has one line.
    public static func starts(in text: String) -> [Int] {
        let text = text as NSString
        var units = [unichar](repeating: 0, count: text.length)
        text.getCharacters(&units, range: NSRange(location: 0, length: text.length))
        var starts = [0]
        for (index, unit) in units.enumerated() {
            if unit == 0x0A || (unit == 0x0D && (index + 1 == units.count || units[index + 1] != 0x0A)) { starts.append(index + 1) }
        }
        return starts
    }

    /// Index of the line that contains `location`.
    public static func line(at location: Int, in starts: [Int]) -> Int {
        var low = 0
        var high = starts.count
        while high - low > 1 {
            let middle = (low + high) / 2
            if starts[middle] <= location { low = middle } else { high = middle }
        }
        return low
    }
}
