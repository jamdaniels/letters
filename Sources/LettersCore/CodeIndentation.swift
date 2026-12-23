import Foundation

/// How a code file is indented, taken from its text.
public struct CodeIndentation: Equatable, Sendable {
    /// One level: a tab or some spaces.
    public let unit: String

    /// The more common of tabs and spaces; `fallback` if nothing is indented. The narrowest indentation is one level,
    /// except a single space, which only aligns (as in block comments).
    public init(of text: String, fallback: String = "    ") {
        var tabs = 0
        var spaces = 0
        var width = Int.max
        text.enumerateLines { line, stop in
            if line.first == "\t" {
                tabs += 1
            } else {
                let count = line.utf8.prefix { $0 == 0x20 }.count
                guard count > 1, count < line.utf8.count else { return }
                spaces += 1
                width = min(width, count)
            }
            stop = tabs + spaces == 1000
        }
        if tabs == 0, spaces == 0 { unit = fallback } else { unit = tabs > spaces ? "\t" : String(repeating: " ", count: min(width, 8)) }
    }

    /// What Tab inserts after `line`, the text before the caret: up to the next level.
    public func insertion(after line: String) -> String {
        guard unit != "\t", !line.contains("\t") else { return unit }
        return String(repeating: " ", count: unit.count - line.count % unit.count)
    }

    public func indented(_ lines: String) -> String {
        lines.replacing(/(?m)^(?=[^\r\n])/, with: unit)
    }

    public func outdented(_ lines: String) -> String {
        unit == "\t" ? lines.replacing(/(?m)^(\t| {1,4})/, with: "") : lines.replacing(/(?m)^(\t| +)/) { match in
            match.output.0.first == "\t" ? "" : match.output.0.dropFirst(unit.count)
        }
    }
}
