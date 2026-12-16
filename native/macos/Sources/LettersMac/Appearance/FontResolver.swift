import AppKit

struct ResolvedFont {
    let font: NSFont
    let matchedCustomFamily: Bool
}

@MainActor
enum FontResolver {
    private struct CacheKey: Equatable {
        let size: Int
        let preset: FontPreset
        let custom: String
    }

    /// Memo of the last resolution: the settings UI and the editor resolve the same font back to back,
    /// and scanning installed font families is the expensive part.
    private static var lastResolved: (key: CacheKey, value: ResolvedFont)?

    static func resolve(for settings: SettingsSnapshot) -> ResolvedFont {
        resolve(size: settings.fontSize, preset: settings.fontPreset, custom: settings.customFont)
    }

    static func resolve(size: Int, preset: FontPreset, custom: String) -> ResolvedFont {
        let key = CacheKey(size: size, preset: preset, custom: custom)
        if let lastResolved, lastResolved.key == key {
            return lastResolved.value
        }
        let value = resolveUncached(size: CGFloat(key.size), preset: key.preset, custom: key.custom)
        lastResolved = (key, value)
        return value
    }

    private static func resolveUncached(size: CGFloat, preset: FontPreset, custom: String) -> ResolvedFont {
        let candidates = custom
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }
            .filter { !$0.isEmpty }
        for candidate in candidates {
            if let font = resolveInstalledFont(named: candidate, size: size)
                ?? resolveSuperfamily(named: candidate, preset: preset, size: size) {
                return ResolvedFont(font: font, matchedCustomFamily: true)
            }
        }
        return ResolvedFont(font: presetFont(preset, size: size), matchedCustomFamily: false)
    }

    /// A name like "Katagami" that is not itself a font, but prefixes installed families ("Katagami Sans",
    /// "Katagami Mono", "Katagami Serif"): picks the family matching the preset, else the closest one.
    private static func resolveSuperfamily(named name: String, preset: FontPreset, size: CGFloat) -> NSFont? {
        let prefix = name.lowercased() + " "
        let families = NSFontManager.shared.availableFontFamilies.filter { $0.lowercased().hasPrefix(prefix) }
        guard !families.isEmpty else { return nil }
        let preferred: [String] = switch preset {
        case .sans: ["sans", "text", "grotesk"]
        case .mono: ["mono", "code"]
        case .serif: ["serif", "text"]
        }
        let suffix = { (family: String) in family.dropFirst(prefix.count).lowercased() }
        let family = preferred.lazy.compactMap { wanted in families.first { suffix($0) == wanted } }.first
            ?? preferred.lazy.compactMap { wanted in families.first { suffix($0).contains(wanted) } }.first
            ?? families.sorted().first!
        return NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: size)
    }

    private static func presetFont(_ preset: FontPreset, size: CGFloat) -> NSFont {
        switch preset {
        case .sans:
            return .systemFont(ofSize: size, weight: .regular)
        case .mono:
            return .monospacedSystemFont(ofSize: size, weight: .regular)
        case .serif:
            return NSFont(name: "Georgia", size: size)
                ?? systemFont(design: .serif, size: size)
                ?? NSFont(name: "Times New Roman", size: size)
                ?? .systemFont(ofSize: size)
        }
    }

    private static func systemFont(design: NSFontDescriptor.SystemDesign, size: CGFloat) -> NSFont? {
        NSFont.systemFont(ofSize: size).fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) }
    }

    private static func resolveInstalledFont(named name: String, size: CGFloat) -> NSFont? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = NSFont(name: trimmed, size: size) {
            return exact
        }

        let lowered = trimmed.lowercased()
        let fontManager = NSFontManager.shared
        if let family = fontManager.availableFontFamilies.first(where: { $0.lowercased() == lowered }),
           let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family]), size: size)
               ?? fontManager.font(withFamily: family, traits: [], weight: 5, size: size) {
            return font
        }
        if let fontName = fontManager.availableFonts.first(where: { $0.lowercased() == lowered }),
           let font = NSFont(name: fontName, size: size) {
            return font
        }

        switch lowered {
        case "sf pro", "sf pro text", "san francisco", "system", "system-ui":
            return .systemFont(ofSize: size, weight: .regular)
        case "sf mono", "ui-monospace", "monospace":
            return .monospacedSystemFont(ofSize: size, weight: .regular)
        case "new york", "ui-serif", "serif":
            return systemFont(design: .serif, size: size)
        case "sf rounded", "ui-rounded":
            return systemFont(design: .rounded, size: size)
        default:
            return nil
        }
    }
}
