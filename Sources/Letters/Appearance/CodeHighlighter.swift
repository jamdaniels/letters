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

    /// Longer texts (UTF-16 units) stay uncolored.
    static let maxLength = 400_000

    /// Common names and extensions HighlightKit doesn't know as aliases.
    private static let aliases = [
        "h": "c", "m": "objectivec", "svelte": "xml", "vue": "xml", "html": "xml", "htm": "xml", "svg": "xml", "plist": "xml", "xaml": "xml",
        "csproj": "xml", "jsx": "javascript", "mjs": "javascript", "cjs": "javascript", "js": "javascript", "rb": "ruby", "ex": "elixir",
        "exs": "elixir", "json5": "json", "jsonl": "json", "shell": "bash", "console": "bash", "fish": "bash", "conf": "ini", "cfg": "ini",
        "env": "ini", "lock": "ini", "tf": "ini", "hcl": "ini", "gradle": "groovy", "sass": "scss", "mod": "go",
    ]
    private static let plain: Set<String> = ["text", "txt", "plaintext", "plain", "md", "markdown", "log"]

    static func language(_ name: String) -> String? {
        let name = name.lowercased()
        guard !name.isEmpty, !plain.contains(name) else { return nil }
        let language = aliases[name] ?? name
        return Highlighter.shared.hasLanguage(named: language) ? language : nil
    }

    static func colors(for code: String, language: String) -> [ColoredRange] {
        Highlighter.shared.highlight(code, as: language).tokens.compactMap { token in
            role(of: token.scopes).map { ColoredRange(range: token.range, role: $0) }
        }
    }

    /// The innermost scope that has a color. Names of functions and variables keep the text color.
    private static func role(of scopes: [String]) -> Role? {
        for scope in scopes.reversed() {
            switch scope {
            case "title.class", "title.class.inherited": return .type
            default: break
            }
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
