import Cocoa

enum Palette {
    private static func srgb(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    /// Resolves per appearance; high-contrast variants apply when Increase Contrast is enabled.
    private static func dynamic(
        light: NSColor,
        dark: NSColor,
        highContrastLight: NSColor? = nil,
        highContrastDark: NSColor? = nil
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua?: dark
            case .accessibilityHighContrastDarkAqua?: highContrastDark ?? dark
            case .accessibilityHighContrastAqua?: highContrastLight ?? light
            default: light
            }
        }
    }

    static let bg = dynamic(light: srgb(0xFAF9F7), dark: srgb(0x1E1F22))

    static let chromeBg = dynamic(
        light: srgb(0xF3F2EF),
        dark: srgb(0x191A1D),
        highContrastLight: srgb(0xECEAE5),
        highContrastDark: srgb(0x141518)
    )

    static let border = dynamic(
        light: NSColor(white: 0, alpha: 0.1),
        dark: NSColor(white: 1, alpha: 0.1),
        highContrastLight: NSColor(white: 0, alpha: 0.28),
        highContrastDark: NSColor(white: 1, alpha: 0.28)
    )

    static let tabActive = dynamic(
        light: srgb(0xFFFFFF),
        dark: srgb(0x2A2C30),
        highContrastLight: srgb(0xFFFFFF),
        highContrastDark: srgb(0x32353B)
    )

    static let tabActiveBorder = dynamic(
        light: NSColor(white: 0, alpha: 0.14),
        dark: NSColor(white: 1, alpha: 0.14),
        highContrastLight: NSColor(white: 0, alpha: 0.35),
        highContrastDark: NSColor(white: 1, alpha: 0.35)
    )

    static let hoverFill = dynamic(
        light: NSColor(white: 0, alpha: 0.055),
        dark: NSColor(white: 1, alpha: 0.07),
        highContrastLight: NSColor(white: 0, alpha: 0.12),
        highContrastDark: NSColor(white: 1, alpha: 0.14)
    )

    static let pressedFill = dynamic(
        light: NSColor(white: 0, alpha: 0.1),
        dark: NSColor(white: 1, alpha: 0.12),
        highContrastLight: NSColor(white: 0, alpha: 0.2),
        highContrastDark: NSColor(white: 1, alpha: 0.22)
    )

    // Accessible contrast against `bg`.
    static let text = dynamic(light: srgb(0x1F2024), dark: srgb(0xE8EAEE))
    static let textSecondary = dynamic(
        light: srgb(0x656870),
        dark: srgb(0x9A9EA7),
        highContrastLight: srgb(0x47494F),
        highContrastDark: srgb(0xB8BAC1)
    )
    static let placeholder = dynamic(
        light: srgb(0x6E727D),
        dark: srgb(0x838790),
        highContrastLight: srgb(0x52555D),
        highContrastDark: srgb(0xA6A9B0)
    )

    static func cgColor(_ color: NSColor, for appearance: NSAppearance) -> CGColor {
        var resolved = NSColor.clear.cgColor
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.cgColor
        }
        return resolved
    }

    static func appearance(for pref: ThemePref) -> NSAppearance? {
        switch pref {
        case .auto: nil
        case .dark: NSAppearance(named: .darkAqua)
        case .light: NSAppearance(named: .aqua)
        }
    }
}

extension NSImage {
    static func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, label: String? = nil) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: label)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight))
    }
}
