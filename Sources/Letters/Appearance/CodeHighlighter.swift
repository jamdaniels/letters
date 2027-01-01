import Cocoa
import HighlightKit
import LettersCore
import UniformTypeIdentifiers

/// What a file is, by its name.
enum DocumentKind: Equatable {
    case text
    case markdown
    case html
    case svg
    case code(language: String)

    init(fileName: String?) {
        guard let fileName else { self = .text; return }
        let fileExtension = (fileName as NSString).pathExtension
        if MarkdownDocument.isMarkdown(fileName: fileName) {
            self = .markdown
        } else if ["html", "htm"].contains(fileExtension.lowercased()) {
            self = .html
        } else if fileExtension.lowercased() == "svg" {
            self = .svg
        } else if let language = CodeHighlighter.language(fileExtension.isEmpty ? fileName : fileExtension) {
            self = .code(language: language)
        } else {
            self = .text
        }
    }

    /// Text and images. False for archives, videos and other files that are certainly neither.
    static func isOpenable(fileName: String) -> Bool {
        let fileExtension = (fileName as NSString).pathExtension
        // Known code first: ".ts" is also a video format.
        guard !fileExtension.isEmpty, CodeHighlighter.language(fileExtension) == nil, let type = UTType(filenameExtension: fileExtension) else { return true }
        return ![UTType.audiovisualContent, .archive, .pdf, .font, .executable, .spreadsheet, .presentation, .database]
            .contains { type.conforms(to: $0) } || type.conforms(to: .text) || type.conforms(to: .image)
    }

    /// Language its source is colored in; nil for prose.
    var codeLanguage: String? {
        switch self {
        case .text, .markdown: nil
        case .html, .svg: CodeHighlighter.language("html")
        case .code(let language): language
        }
    }
}

/// Muted code colors on top of HighlightKit's tokens.
enum CodeHighlighter {
    enum Role: Sendable {
        case comment, keyword, string, number, type

        var color: NSColor {
            switch self {
            case .comment: Palette.textMuted
            case .keyword: Palette.codeKeyword
            case .string: Palette.codeString
            case .number: Palette.codeNumber
            case .type: Palette.codeType
            }
        }
    }

    struct ColoredRange: Sendable {
        let range: NSRange
        let role: Role
    }

    private static let highlighter = Highlighter(languages: LanguageCatalog.all + MoreLanguages.all)

    /// Longer texts (UTF-16 units) stay uncolored.
    static let maxLength = 400_000

    /// Common names and extensions HighlightKit doesn't know as aliases.
    private static let aliases = [
        "h": "c", "m": "objectivec", "svelte": "xml", "vue": "xml", "html": "xml", "htm": "xml", "svg": "xml", "plist": "xml", "xaml": "xml",
        "csproj": "xml", "jsx": "javascript", "mjs": "javascript", "cjs": "javascript", "js": "javascript", "rb": "ruby",
        "json5": "json", "jsonl": "json", "shell": "bash", "console": "bash", "fish": "bash", "conf": "ini", "cfg": "ini",
        "env": "ini", "lock": "ini", "gradle": "groovy", "sass": "scss", "mod": "go", "pyi": "python", "bzl": "python", "hrl": "erlang",
        "cljs": "clojure", "cljc": "clojure", "fsx": "fsharp", "fsi": "fsharp", "mli": "ocaml", "psm1": "powershell", "psd1": "powershell",
        "sbt": "scala", "ipynb": "json", "astro": "xml", "ino": "cpp", "metal": "cpp", "glsl": "cpp", "hlsl": "cpp",
    ]
    private static let plain: Set<String> = ["text", "txt", "plaintext", "plain", "md", "markdown", "log"]

    static func language(_ name: String) -> String? {
        let name = name.lowercased()
        guard !name.isEmpty, !plain.contains(name) else { return nil }
        let language = aliases[name] ?? name
        return highlighter.hasLanguage(named: language) ? language : nil
    }

    /// Colored in parts of about this size: some texts take time that grows with the square of their length, up to half a
    /// second for a part.
    private static let partLength = 2000

    private final class Colors { let ranges: [ColoredRange]; init(_ ranges: [ColoredRange]) { self.ranges = ranges } }
    private nonisolated(unsafe) static let cache: NSCache<NSString, Colors> = {
        let cache = NSCache<NSString, Colors>()
        // The editor adds a text for every edit.
        cache.totalCostLimit = 50_000_000
        return cache
    }()

    /// The rest of the text stays uncolored when the time is over.
    static func colors(for code: String, language: String, until deadline: ContinuousClock.Instant = .now + .seconds(1)) -> [ColoredRange] {
        let key = "\(language)\n\(code)" as NSString
        if let colors = cache.object(forKey: key) { return colors.ranges }
        let hasTime = deadline - .now > .milliseconds(500)
        let text = code as NSString
        var (ranges, start, state): ([ColoredRange], Int, Continuation?) = ([], 0, nil)
        while start < text.length, ContinuousClock.now < deadline, !Task.isCancelled {
            let end = endOfPart(from: start, in: text)
            let result = highlighter.highlight(text.substring(with: NSRange(location: start, length: end - start)), as: language, continuation: state)
            state = result.continuation
            for token in result.tokens {
                guard let role = role(of: token.scopes) else { continue }
                ranges.append(ColoredRange(range: NSRange(location: start + token.range.location, length: token.range.length), role: role))
            }
            start = end
        }
        // A text that ran out of time would again, unless there was little left for it.
        if !Task.isCancelled, start == text.length || hasTime {
            cache.setObject(Colors(ranges), forKey: key, cost: text.length * 2 + ranges.count * MemoryLayout<ColoredRange>.stride)
        }
        return ranges
    }

    /// After a line, or within one that is longer than a part.
    private static func endOfPart(from start: Int, in text: NSString) -> Int {
        guard start + partLength < text.length else { return text.length }
        let lineBreak = text.rangeOfCharacter(from: .newlines, options: .backwards, range: NSRange(location: start, length: partLength))
        return lineBreak.location == NSNotFound ? text.rangeOfComposedCharacterSequence(at: start + partLength).location : NSMaxRange(lineBreak)
    }

    /// The innermost scope that has a color. Names of functions and variables keep the text color.
    private static func role(of scopes: [String]) -> Role? {
        for scope in scopes.reversed() {
            if scope == "title.class" || scope == "title.class.inherited" { return .type }
            switch scope.prefix(while: { $0 != "." }) {
            case "comment", "quote", "meta", "doctag": return .comment
            case "keyword", "name", "selector-tag": return .keyword
            case "string", "regexp", "char", "link", "symbol", "addition": return .string
            case "number", "literal", "deletion": return .number
            case "type", "built_in", "attr", "attribute", "section", "selector-class", "selector-id": return .type
            case "subst": return nil
            default: continue
            }
        }
        return nil
    }
}
