import AppKit
import LettersCore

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

    static func resolve(settings: Settings) -> ResolvedFont {
        let key = CacheKey(
            size: Settings.clampFontSize(settings.fontSize),
            preset: settings.fontPreset,
            custom: settings.customFont.trimmingCharacters(in: .whitespacesAndNewlines)
        )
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
            if let font = resolveInstalledFont(named: candidate, size: size) {
                return ResolvedFont(font: font, matchedCustomFamily: true)
            }
        }
        return ResolvedFont(font: presetFont(preset, size: size), matchedCustomFamily: false)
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
