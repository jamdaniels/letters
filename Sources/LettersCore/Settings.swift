import Foundation

public enum LettersDefaults {
    public static let tabTitle = "Untitled"
    public static let maxTitleLength = 60
    public static let placeholder = "Start writing..."
    public static let fontSize = 15
    public static let minFontSize = 12
    public static let maxFontSize = 28
    /// Longest line of text, in average characters.
    public static let contentWidth = 90
    public static let minContentWidth = 60
    public static let maxContentWidth = 140
    public static let contentWidthStep = 10
    public static let sidebarWidth: CGFloat = 220
    public static let minSidebarWidth: CGFloat = 200
    public static let maxSidebarWidth: CGFloat = 420
    public static let defaultWindowWidth: CGFloat = 900
    public static let defaultWindowHeight: CGFloat = 640
    public static let minWindowWidth: CGFloat = 520
    public static let minWindowHeight: CGFloat = 380
    public static let autosaveDebounceSeconds: TimeInterval = 0.45
    /// Longest time uninterrupted typing can postpone an autosave.
    public static let autosaveMaxDelaySeconds: TimeInterval = 5
}

public enum ThemePref: String, CaseIterable, Codable, Sendable {
    case auto
    case dark
    case light

    public var label: String {
        switch self {
        case .auto: "Auto"
        case .dark: "Dark"
        case .light: "Light"
        }
    }

    public init(normalized raw: String?) {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "dark": self = .dark
        case "light": self = .light
        default: self = .auto
        }
    }
}

public enum FontPreset: String, CaseIterable, Codable, Sendable {
    case sans
    case mono
    case serif

    public var label: String {
        switch self {
        case .sans: "Sans"
        case .mono: "Mono"
        case .serif: "Serif"
        }
    }

    public init(normalized raw: String?) {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "mono", "monospace": self = .mono
        case "serif": self = .serif
        default: self = .sans
        }
    }
}

/// How files that can be edited open.
public enum OpenMode: String, CaseIterable, Codable, Sendable {
    /// Read-only, with Markdown, HTML and SVG rendered.
    case view
    case edit

    public var label: String {
        switch self {
        case .view: "View"
        case .edit: "Edit"
        }
    }
}

public struct Settings: Equatable, Sendable {
    public var theme: ThemePref
    /// Always within `minFontSize...maxFontSize`.
    public var fontSize: Int {
        didSet { fontSize = Settings.clampFontSize(fontSize) }
    }
    public var fontPreset: FontPreset
    /// Always trimmed.
    public var customFont: String {
        didSet { customFont = customFont.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    public var spellcheck: Bool
    /// Longest line in characters, within `minContentWidth...maxContentWidth`; nil uses the full window width.
    public var contentWidth: Int? {
        didSet { contentWidth = contentWidth.map(Settings.clampContentWidth) }
    }

    /// Liquid Glass behind the sidebar instead of the plain background.
    public var glassSidebar: Bool
    public var openMode: OpenMode

    public init(
        theme: ThemePref = .auto,
        fontSize: Int = LettersDefaults.fontSize,
        fontPreset: FontPreset = .sans,
        customFont: String = "",
        spellcheck: Bool = true,
        contentWidth: Int? = LettersDefaults.contentWidth,
        glassSidebar: Bool = true,
        openMode: OpenMode = .view
    ) {
        self.theme = theme
        self.fontSize = Settings.clampFontSize(fontSize)
        self.fontPreset = fontPreset
        self.customFont = customFont.trimmingCharacters(in: .whitespacesAndNewlines)
        self.spellcheck = spellcheck
        self.contentWidth = contentWidth.map(Settings.clampContentWidth)
        self.glassSidebar = glassSidebar
        self.openMode = openMode
    }

    public static func clampContentWidth(_ width: Int) -> Int {
        min(max(width, LettersDefaults.minContentWidth), LettersDefaults.maxContentWidth)
    }

    /// The next wider or narrower width; full width comes after the widest one.
    public func steppedContentWidth(wider: Bool) -> Int? {
        guard let contentWidth else { return wider ? nil : LettersDefaults.maxContentWidth }
        if wider, contentWidth >= LettersDefaults.maxContentWidth { return nil }
        return Settings.clampContentWidth(contentWidth + (wider ? 1 : -1) * LettersDefaults.contentWidthStep)
    }

    public static func clampFontSize(_ size: Int) -> Int {
        size <= 0 ? LettersDefaults.fontSize : min(max(size, LettersDefaults.minFontSize), LettersDefaults.maxFontSize)
    }
}

extension Settings: Codable {
    private enum CodingKeys: String, CodingKey {
        case theme
        case font_size
        case font_preset
        case custom_font
        case spellcheck
        /// 0 is the full window width.
        case content_width
        case glass_sidebar
        case open_mode
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func string(_ key: CodingKeys) -> String? {
            try? c.decodeIfPresent(String.self, forKey: key)
        }
        func size(_ key: CodingKeys) -> Int? {
            guard let value = try? c.decodeIfPresent(Double.self, forKey: key) else { return nil }
            return Int(exactly: value.rounded())
        }
        self.init(
            theme: ThemePref(normalized: string(.theme)),
            fontSize: size(.font_size) ?? LettersDefaults.fontSize,
            fontPreset: FontPreset(normalized: string(.font_preset)),
            customFont: string(.custom_font) ?? "",
            spellcheck: (try? c.decodeIfPresent(Bool.self, forKey: .spellcheck)) ?? true,
            contentWidth: size(.content_width).map { $0 == 0 ? nil : $0 } ?? LettersDefaults.contentWidth,
            glassSidebar: (try? c.decodeIfPresent(Bool.self, forKey: .glass_sidebar)) ?? true,
            openMode: string(.open_mode).flatMap(OpenMode.init) ?? .view
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(theme, forKey: .theme)
        try c.encode(fontSize, forKey: .font_size)
        try c.encode(fontPreset, forKey: .font_preset)
        try c.encode(customFont, forKey: .custom_font)
        try c.encode(spellcheck, forKey: .spellcheck)
        try c.encode(contentWidth ?? 0, forKey: .content_width)
        try c.encode(glassSidebar, forKey: .glass_sidebar)
        try c.encode(openMode, forKey: .open_mode)
    }
}
