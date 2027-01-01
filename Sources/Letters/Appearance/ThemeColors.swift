import LettersCore

/// The colors a theme brings along, for light or dark mode. All others are made from them or the same in every theme.
///
/// Against `bg`, all text and code colors have a contrast of at least 4.5, and with Increase Contrast the quieter text
/// colors at least 7. Official colors that are too faint keep their hue and are only as much darker or lighter as needed.
struct ThemeColors: Sendable {
    struct Texts: Sendable {
        var primary, secondary, muted, placeholder: UInt32
    }

    var bg: UInt32
    var text: Texts
    var highContrastText: Texts
    /// A dragged tab.
    var raised, highContrastRaised: UInt32
    /// Everything else in code keeps the text color, and comments are muted.
    var keyword, string, number, type: UInt32
}

extension ColorTheme {
    func colors(isDark: Bool) -> ThemeColors {
        switch (self, isDark) {
        case (.letters, false): ThemeColors(
            bg: 0xFAF9F7,
            text: .init(primary: 0x1F2024, secondary: 0x656870, muted: 0x6A6D76, placeholder: 0x6E727D),
            highContrastText: .init(primary: 0x1F2024, secondary: 0x47494F, muted: 0x4F5158, placeholder: 0x52555D),
            raised: 0xE6E5E3, highContrastRaised: 0xFFFFFF,
            keyword: 0x8A4A6C, string: 0x526C3D, number: 0x95572B, type: 0x3D6080
        )
        case (.letters, true): ThemeColors(
            bg: 0x1E1F22,
            text: .init(primary: 0xE8EAEE, secondary: 0x9A9EA7, muted: 0x898C95, placeholder: 0x838790),
            highContrastText: .init(primary: 0xE8EAEE, secondary: 0xB8BAC1, muted: 0xADAFB5, placeholder: 0xA6A9B0),
            raised: 0x4E5053, highContrastRaised: 0x6D6E71,
            keyword: 0xCBA3BA, string: 0xAABD92, number: 0xD4A985, type: 0x97B4CD
        )
        // GitHub Light Default and GitHub Dark Default.
        case (.github, false): ThemeColors(
            bg: 0xFFFFFF,
            text: .init(primary: 0x1F2328, secondary: 0x59636E, muted: 0x59636E, placeholder: 0x6E7782),
            highContrastText: .init(primary: 0x1F2328, secondary: 0x474F58, muted: 0x4C545E, placeholder: 0x535962),
            raised: 0xEAEEF2, highContrastRaised: 0xFFFFFF,
            keyword: 0xCF222E, string: 0x0A3069, number: 0x0550AE, type: 0x953800
        )
        case (.github, true): ThemeColors(
            bg: 0x0D1117,
            text: .init(primary: 0xF0F6FC, secondary: 0x9198A1, muted: 0x9198A1, placeholder: 0x777D86),
            highContrastText: .init(primary: 0xF0F6FC, secondary: 0xA7ADB4, muted: 0x9FA5AD, placeholder: 0x9A9FA5),
            raised: 0x3D444D, highContrastRaised: 0x656C76,
            keyword: 0xFF7B72, string: 0xA5D6FF, number: 0x79C0FF, type: 0xFFA657
        )
        // Atom's One Light and One Dark.
        case (.one, false): ThemeColors(
            bg: 0xFAFAFA,
            text: .init(primary: 0x383A42, secondary: 0x666974, muted: 0x707075, placeholder: 0x737375),
            highContrastText: .init(primary: 0x383A42, secondary: 0x494B53, muted: 0x505154, placeholder: 0x555556),
            raised: 0xE5E5E6, highContrastRaised: 0xFFFFFF,
            keyword: 0xA626A4, string: 0x408140, number: 0x986801, type: 0x017AAE
        )
        case (.one, true): ThemeColors(
            bg: 0x282C34,
            text: .init(primary: 0xABB2BF, secondary: 0x989EAA, muted: 0x91969E, placeholder: 0x8E939C),
            highContrastText: .init(primary: 0xD1D5DC, secondary: 0xC4C8CE, muted: 0xBDBFC4, placeholder: 0xB6B9BF),
            raised: 0x495162, highContrastRaised: 0x5C6370,
            keyword: 0xC678DD, string: 0x98C379, number: 0xD19A66, type: 0x56B6C2
        )
        // Latte and Mocha.
        case (.catppuccin, false): ThemeColors(
            bg: 0xEFF1F5,
            text: .init(primary: 0x4C4F69, secondary: 0x5C5F77, muted: 0x686A7B, placeholder: 0x6B6D7B),
            highContrastText: .init(primary: 0x3A3C50, secondary: 0x434557, muted: 0x4A4B57, placeholder: 0x4F505A),
            raised: 0xCCD0DA, highContrastRaised: 0xFFFFFF,
            keyword: 0x8839EF, string: 0x327D22, number: 0xBB4A08, type: 0x996114
        )
        case (.catppuccin, true): ThemeColors(
            bg: 0x1E1E2E,
            text: .init(primary: 0xCDD6F4, secondary: 0xA6ADC8, muted: 0x9399B2, placeholder: 0x81869D),
            highContrastText: .init(primary: 0xCDD6F4, secondary: 0xB2B8CF, muted: 0xACB0C4, placeholder: 0xA6AABA),
            raised: 0x45475A, highContrastRaised: 0x6C7086,
            keyword: 0xCBA6F7, string: 0xA6E3A1, number: 0xFAB387, type: 0xF9E2AF
        )
        // With medium contrast, its default.
        case (.gruvbox, false): ThemeColors(
            bg: 0xFBF1C7,
            text: .init(primary: 0x3C3836, secondary: 0x665C54, muted: 0x75695D, placeholder: 0x786B5F),
            highContrastText: .init(primary: 0x3C3836, secondary: 0x4C443E, muted: 0x534A42, placeholder: 0x584F46),
            raised: 0xEBDBB2, highContrastRaised: 0xF9F5D7,
            keyword: 0x9D0006, string: 0x75700E, number: 0x8F3F71, type: 0x976211
        )
        case (.gruvbox, true): ThemeColors(
            bg: 0x282828,
            text: .init(primary: 0xEBDBB2, secondary: 0xBDAE93, muted: 0x9D9082, placeholder: 0x9B8D7F),
            highContrastText: .init(primary: 0xEBDBB2, secondary: 0xCDC1AD, muted: 0xC1B9B0, placeholder: 0xBBB2A8),
            raised: 0x504945, highContrastRaised: 0x665C54,
            keyword: 0xFB5541, string: 0xB8BB26, number: 0xD3869B, type: 0xFABD2F
        )
        }
    }
}
