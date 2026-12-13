import Foundation

public enum LettersDefaults {
    public static let tabTitle = "Untitled"
    public static let placeholder = "Start writing..."
    public static let fontSize = 15
    public static let minFontSize = 12
    public static let maxFontSize = 28
    public static let defaultWindowWidth: CGFloat = 900
    public static let defaultWindowHeight: CGFloat = 640
    public static let minWindowWidth: CGFloat = 520
    public static let minWindowHeight: CGFloat = 380
    public static let autosaveDebounceSeconds: TimeInterval = 0.45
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

    public init(
        theme: ThemePref = .auto,
        fontSize: Int = LettersDefaults.fontSize,
        fontPreset: FontPreset = .sans,
        customFont: String = "",
        spellcheck: Bool = true
    ) {
        self.theme = theme
        self.fontSize = Settings.clampFontSize(fontSize)
        self.fontPreset = fontPreset
        self.customFont = customFont.trimmingCharacters(in: .whitespacesAndNewlines)
        self.spellcheck = spellcheck
    }

    public static func clampFontSize(_ size: Int) -> Int {
        size <= 0 ? LettersDefaults.fontSize : min(max(size, LettersDefaults.minFontSize), LettersDefaults.maxFontSize)
    }
}

extension Settings: Codable {
    private enum CodingKeys: String, CodingKey {
        case theme
        case font_size
        case fontSize
        case font_preset
        case fontPreset
        case fontFamily
        case custom_font
        case customFont
        case spellcheck
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func string(_ keys: CodingKeys...) -> String? {
            keys.lazy.compactMap { try? c.decodeIfPresent(String.self, forKey: $0) }.first
        }
        func size(_ key: CodingKeys) -> Int? {
            guard let value = try? c.decodeIfPresent(Double.self, forKey: key), value.isFinite else { return nil }
            return Int(value.rounded())
        }
        self.init(
            theme: ThemePref(normalized: string(.theme)),
            fontSize: size(.font_size) ?? size(.fontSize) ?? LettersDefaults.fontSize,
            fontPreset: FontPreset(normalized: string(.font_preset, .fontPreset, .fontFamily)),
            customFont: string(.custom_font, .customFont) ?? "",
            spellcheck: (try? c.decodeIfPresent(Bool.self, forKey: .spellcheck)) ?? true
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(theme, forKey: .theme)
        try c.encode(fontSize, forKey: .font_size)
        try c.encode(fontPreset, forKey: .font_preset)
        try c.encode(customFont, forKey: .custom_font)
        try c.encode(spellcheck, forKey: .spellcheck)
    }
}
