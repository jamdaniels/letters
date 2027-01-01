import HighlightKit

/// Grammars for languages HighlightKit doesn't have. They only tell apart what `CodeHighlighter` colors.
enum MoreLanguages {
    static let all = [blood, elixir, graphql, hcl, julia, latex, protobuf, zig]

    /// Keywords, types and string tokens: the compiler's own list (compiler/syntax/parse/token/kinds.blood).
    private static let blood = language("blood") {
        let escape = Mode(match: #"\\(?:u\{[^}\n]*\}|.)|\$\$"#)
        let hole = Mode(scope: "subst", begin: #"\$\{"#, end: #"\}"#)
        let name = Mode(scope: "subst", match: #"\$[A-Za-z_]\w*"#)
        let code = [
            CommonModes.cLineCommentMode,
            // The name only; arguments are colored like other code.
            Mode(scope: "meta", match: #"@#?[A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*"#),
            // Ends at a quote with as many # as at the start.
            Mode(scope: "string", begin: #"\br(#*)""#, end: ##""(#*)"##, endSameAsBegin: true),
            Mode(scope: "string", begin: .re(threeQuotes + #"(?=[ \t]*$)"#), end: .re(#"^[ \t]*"# + threeQuotes), contains: [escape, hole, name]),
            Mode(scope: "string", begin: #"\b[bc]""#, end: #""|$"#, contains: [escape]),
            Mode(scope: "string", begin: "\"", end: #""|$"#, contains: [escape, hole, name]),
            character,
            Mode(match: #"\br#[A-Za-z_]\w*"#),
            // Words that are only keywords in some places, used as the name of a member, field or parameter.
            Mode(match: #"\.[a-z_]\w*|\b(?!self\b)[a-z_]\w*(?=[ \t]*:)"#),
            Mode(scope: "keyword", match: #"\b(?:scope(?=\s*[{(])|with_timeout(?=\s*\()|(?:fork|all|race|race_ok)(?=\s*\{))"#),
            number(suffix: "(?:[ui](?:8|16|32|64)|f(?:32|64))?"),
            capitalized,
        ]
        let keywords: Keywords = [
            "keyword": """
            namespace priv pub fn struct enum const test prop requires ensures view mut move let if else match loop for recur continue \
            while return break region self assert fail try provide quote dyn is as in where from needs fails catch extern service \
            layer bundle default trait impl type linear defer errdefer shareable
            """,
            "literal": "true false",
            "type": "bool str u8 u16 u32 u64 i8 i16 i32 i64 f16 f32 f64 simd buf",
        ]
        fill(hole, with: code, keywords: keywords)
        return Mode(keywords: keywords, contains: [Mode(scope: "comment", match: #"\A#!.*"#)] + code)
    }

    private static let zig = language("zig", aliases: ["zon"]) {
        Mode(
            keywords: [
                "keyword": """
                addrspace align allowzero and anyframe anytype asm async await break callconv catch comptime const continue defer else \
                enum errdefer error export extern fn for if inline linksection noalias noinline nosuspend opaque or orelse packed pub \
                resume return struct suspend switch test threadlocal try union unreachable usingnamespace var volatile while
                """,
                "literal": "true false null undefined",
                "type": """
                bool void noreturn type anyerror anyopaque comptime_int comptime_float isize usize f16 f32 f64 f80 f128 c_char c_short \
                c_ushort c_int c_uint c_long c_ulong c_longlong c_ulonglong c_longdouble
                """,
            ],
            contains: [
                CommonModes.cLineCommentMode,
                // Each line of a multiline string starts with it.
                Mode(scope: "string", match: #"\\\\.*"#),
                // A name in quotes.
                Mode(begin: #"@""#, end: #""|$"#, contains: [Mode(match: #"\\."#)]),
                string("\""),
                character,
                Mode(scope: "built_in", match: #"@[A-Za-z_]\w*"#),
                Mode(match: #"\.[a-z_]\w*"#),
                Mode(scope: "type", match: #"\b[iu]\d+\b"#),
                number(),
                capitalized,
            ]
        )
    }

    private static let elixir = language("elixir", aliases: ["ex", "exs"]) {
        let escape = CommonModes.backslashEscape
        let hole = Mode(scope: "subst", begin: #"#\{"#, end: #"\}"#)
        let quotes = [(threeQuotes, threeQuotes), ("'''", "'''"), ("\"", "\""), ("'", "'")]
        let brackets = [("/", "/"), (#"\|"#, #"\|"#), (#"\("#, #"\)"#), (#"\["#, #"\]"#), (#"\{"#, #"\}"#), ("<", ">")]
        let code = [
            CommonModes.hashCommentMode,
            // Sigils; those with a capital letter have no escapes, apart from the end, and no interpolation.
            Mode(scope: "string", contains: [escape, hole], variants: (quotes + brackets).map { Mode(begin: .re("~[a-z]" + $0), end: .re($1 + "[a-z]*")) }),
            Mode(scope: "string", variants: (quotes + brackets).map { start, end in
                Mode(begin: .re("~[A-Z][A-Z0-9]*" + start), end: .re(end + "[a-z]*"), contains: [Mode(match: .re(#"\\"# + end))])
            }),
            // Names in keyword lists, except for do: and the like, and atoms.
            Mode(scope: "symbol", match: #"(?<![\w:.])(?!(?:do|else|after|catch|rescue):)[A-Za-z_]\w*[?!]?:(?=\s)|(?<![\w:]):(?:[A-Za-z_][\w@]*[?!]?|"(?:\\.|[^"\\\n])*")"#),
            Mode(scope: "string", contains: [escape, hole], variants: quotes.map { Mode(begin: .re($0), end: .re($1)) }),
            // ?a and ?\n, but not the end of a name such as valid?
            Mode(scope: "string", match: #"(?<![\w?!])\?(?:\\.|[^\s\\])"#),
            Mode(scope: "attr", match: #"@[a-z_]\w*"#),
            Mode(match: #"\.(?<=[\w)\]}]\.)[a-z_]\w*[?!]?"#),
            number(),
            capitalized,
        ]
        let keywords = Keywords(pattern: #"[A-Za-z_]\w*[?!]?"#, [
            "keyword": """
            after alias and case catch cond def defdelegate defexception defguard defguardp defimpl defmacro defmacrop defmodule defn \
            defnp defoverridable defp defprotocol defstruct do else end fn for if import in not or quote raise receive require reraise \
            rescue super throw try unless unquote unquote_splicing use when with
            """,
            "literal": "true false nil",
        ])
        fill(hole, with: code, keywords: keywords)
        return Mode(keywords: keywords, contains: code)
    }

    private static let julia = language("julia", aliases: ["jl"]) {
        let escape = CommonModes.backslashEscape
        let hole = Mode(scope: "subst", begin: #"\$\("#, end: #"\)"#)
        let name = Mode(scope: "subst", match: #"\$[A-Za-z_]\w*!?"#)
        let code = [
            CommonModes.comment("#=", "=#") { $0.contains = [Mode.selfReference] },
            CommonModes.hashCommentMode,
            // With a prefix, as in r"\d+", there is no interpolation.
            Mode(scope: "string", contains: [escape], variants: [
                Mode(begin: .re(#"\b[A-Za-z_]\w*"# + threeQuotes), end: .re(threeQuotes + "[a-z]*")),
                Mode(begin: #"\b[A-Za-z_]\w*""#, end: #""[a-z]*"#),
            ]),
            Mode(scope: "string", contains: [escape, hole, name], variants: [
                Mode(begin: .re(threeQuotes), end: .re(threeQuotes)), Mode(begin: "\"", end: "\""), Mode(begin: "```", end: "```"), Mode(begin: "`", end: "`"),
            ]),
            // Not the ' that transposes a matrix.
            Mode(scope: "string", match: #"(?<![\w)\]}.'"])'(?:\\[^'\n]{1,9}|\\'|[^\\'\n])'"#),
            Mode(scope: "symbol", match: #"(?<![\w:)\]}"'.?<>]):[A-Za-z_]\w*!?"#),
            Mode(scope: "built_in", match: #"@[A-Za-z_]\w*!?"#),
            Mode(match: #"\.(?<=[\w)\]]\.)[a-z_]\w*!?"#),
            Mode(scope: "keyword", match: #"\b(?:(?:abstract|primitive)(?=\s+type\b)|mutable(?=\s+struct\b)|type(?=\s+[A-Z]))"#),
            number(suffix: "(?:im\\b)?"),
            capitalized,
        ]
        let keywords: Keywords = [
            "keyword": """
            baremodule begin break catch const continue do else elseif end export finally for function global if import in isa let local \
            macro module public quote return struct try using where while
            """,
            "literal": "true false nothing missing",
        ]
        fill(hole, with: code, keywords: keywords, brackets: (#"\("#, #"\)"#))
        return Mode(keywords: keywords, contains: code)
    }

    private static let protobuf = language("protobuf", aliases: ["proto"]) {
        Mode(
            keywords: [
                "keyword": """
                enum export extend extensions group import local message oneof option optional package public repeated required \
                reserved returns rpc service stream to weak
                """,
                "literal": "true false max inf nan",
                "type": """
                double float int32 int64 uint32 uint64 sint32 sint64 fixed32 fixed64 sfixed32 sfixed64 bool string bytes map
                """,
            ],
            contains: [
                CommonModes.cLineCommentMode,
                CommonModes.cBlockCommentMode,
                string("\""), string("'"),
                Mode(scope: "keyword", match: #"^(?:syntax|edition)\b"#),
                // Fields may have the name of a keyword or type.
                Mode(match: #"\b[A-Za-z_]\w*(?=[ \t]*=)|\.[a-z_]\w*"#),
                number(),
                capitalized,
            ]
        )
    }

    private static let graphql = language("graphql", aliases: ["gql"]) {
        let definitions = "(?:query|mutation|subscription|fragment|schema|scalar|type|interface|union|enum|input|directive)"
        return Mode(
            keywords: ["literal": "true false null"],
            contains: [
                CommonModes.hashCommentMode,
                Mode(scope: "string", begin: .re(threeQuotes), end: .re(threeQuotes), contains: [Mode(match: .re(#"\\"# + threeQuotes))]),
                string("\""),
                // Fields may have these names too, but not at the start of a line with a name after it.
                Mode(scope: "keyword", match: .re(#"^(?:extend[ \t]+)?"# + definitions + #"\b|^[ \t]+(?:extend[ \t]+)?"# + definitions + #"(?=[ \t]+[@A-Za-z_])"#)),
                Mode(scope: "keyword", match: #"\bon(?=\s+[A-Z])|\bimplements(?=\s+[&A-Z])|\brepeatable(?=\s+on\b)"#),
                Mode(scope: "meta", match: #"@[A-Za-z_]\w*"#),
                Mode(match: #"\b[A-Za-z_]\w*(?=[ \t]*:)"#),
                number(),
                capitalized,
            ]
        )
    }

    /// Terraform and other HashiCorp files.
    private static let hcl = language("hcl", aliases: ["terraform", "tf", "tfvars"]) {
        let escape = Mode(match: #"\\.|\$\$\{|%%\{"#)
        let hole = Mode(scope: "subst", begin: #"[$%]\{"#, end: #"\}"#)
        let code = [
            CommonModes.hashCommentMode,
            CommonModes.cLineCommentMode,
            CommonModes.cBlockCommentMode,
            Mode(scope: "string", begin: #"<<[-~]?([A-Za-z_]\w*)[ \t]*$"#, end: #"^[ \t]*([A-Za-z_]\w*)[ \t]*$"#, endSameAsBegin: true, contains: [hole]),
            Mode(scope: "string", begin: "\"", end: #""|$"#, contains: [escape, hole]),
            // A block, such as resource "type" "name" {
            Mode(scope: "keyword", match: #"^[ \t]*[A-Za-z_][\w-]*(?=(?:[ \t]+"[^"\n]*")*[ \t]*\{)"#),
            Mode(scope: "attr", match: #"^[ \t]*[A-Za-z_][\w-]*(?=[ \t]*=(?![=>]))"#),
            Mode(match: #"\.[A-Za-z_][\w-]*"#),
            number(),
        ]
        let keywords: Keywords = [
            "keyword": "for in if else endif endfor",
            "literal": "true false null",
            "type": "string number bool list map set object tuple any",
        ]
        fill(hole, with: code, keywords: keywords)
        return Mode(keywords: keywords, contains: code)
    }

    private static let latex = language("latex", aliases: ["tex", "sty", "cls"]) {
        Mode(
            contains: [
                CommonModes.comment("%", "$"),
                Mode(
                    scope: "string", begin: #"\\begin\{(verbatim\*?|lstlisting|minted)\}"#, end: #"\\end\{(verbatim\*?|lstlisting|minted)\}"#,
                    endSameAsBegin: true
                ),
                Mode(scope: [1: "keyword", 3: "type"], match: [#"\\(?:begin|end)"#, #"\{"#, #"[A-Za-z]+\*?"#]),
                Mode(scope: "keyword", match: #"\\(?:[A-Za-z@]+\*?|[^A-Za-z@\s])"#),
                Mode(scope: "string", match: #"\$\$(?:\\.|[^$\\]){1,2000}\$\$|\$(?:\\.|[^$\\\n])+\$"#),
            ]
        )
    }

    private static func language(_ name: String, aliases: [String] = [], root: @escaping @Sendable () -> Mode) -> LanguageDescriptor {
        LanguageDescriptor(name: name, aliases: aliases) { LanguageDefinition(name: name, root: root()) }
    }

    // MARK: Parts of several languages. New ones every time, because HighlightKit changes them.

    private static let threeQuotes = "\"\"\""

    /// A character in quotes.
    private static var character: Mode {
        Mode(scope: "string", match: #"'(?:\\(?:u\{[^}\n]*\}|x\w\w|.)|[^\\'\n])'"#)
    }

    /// The name of a type.
    private static var capitalized: Mode {
        Mode(scope: "type", match: #"\b[A-Z]\w*"#)
    }

    /// Also hexadecimal, octal and binary. Stops before the dots of a range such as 0..9.
    private static func number(suffix: String = "") -> Mode {
        Mode(scope: "number", match: .re(#"\b(?:0[xX][0-9A-Fa-f_]+(?:\.[0-9A-Fa-f_]+)?(?:[pP][+-]?\d+)?|0[oO][0-7_]+|0[bB][01_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d[\d_]*)?)"# + suffix))
    }

    /// On one line, with \ before special characters.
    private static func string(_ quote: String) -> Mode {
        Mode(scope: "string", begin: .re(quote), end: .re(quote + "|$"), contains: [Mode(match: #"\\."#)])
    }

    /// Colors an interpolation like other code. Brackets within it don't end it.
    private static func fill(_ hole: Mode, with code: [Mode], keywords: Keywords, brackets: (String, String) = (#"\{"#, #"\}"#)) {
        hole.contains = [Mode(begin: .re(brackets.0), end: .re(brackets.1), contains: [Mode.selfReference] + code)] + code
        hole.keywords = keywords
    }
}
