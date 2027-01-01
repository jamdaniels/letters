import Cocoa
import LettersCore
import Testing
@testable import Letters

@MainActor
@Suite(.serialized)
final class ThemeTests {
    isolated deinit { Palette.theme = .default }

    private func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ color: UInt32) -> Double {
            let parts = [16, 8, 0].map { shift -> Double in
                let value = Double((color >> shift) & 0xFF) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
        }
        let (a, b) = (luminance(a), luminance(b))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    @Test(arguments: ColorTheme.allCases, [false, true])
    func textIsReadable(theme: ColorTheme, isDark: Bool) {
        let colors = theme.colors(isDark: isDark)
        let (text, strong) = (colors.text, colors.highContrastText)
        for color in [text.primary, text.secondary, text.muted, text.placeholder, colors.keyword, colors.string, colors.number, colors.type] {
            #expect(contrast(color, colors.bg) >= 4.5, "\(String(color, radix: 16))")
        }
        for color in [strong.primary, strong.secondary, strong.muted, strong.placeholder] {
            #expect(contrast(color, colors.bg) >= 7, "\(String(color, radix: 16)) with Increase Contrast")
        }
    }

    /// Text and views keep their colors when the theme changes, so the same color must give another value.
    @Test func colorsFollowTheTheme() throws {
        let appearance = try #require(NSAppearance(named: .darkAqua))
        for theme in ColorTheme.allCases + [.default] {
            Palette.theme = theme
            let color = NSColor(cgColor: Palette.cgColor(Palette.bg, for: appearance))
            #expect(color == Palette.srgb(theme.colors(isDark: true).bg))
        }
    }

    @Test func diagramsAreDrawnForEachTheme() async {
        let source = "flowchart LR\nTheme --> Diagram"
        let store = DiagramStore()
        store.executable = DiagramTests.executable
        // Other tests can change the theme during an await.
        Palette.theme = .default
        await store.load([source])
        Palette.theme = .default
        #expect(store.diagram(for: source) != nil)
        Palette.theme = .gruvbox
        #expect(!store.isKnown(source))
        // The theme changes while it is drawn.
        Task { Palette.theme = .one }
        await store.load([source])
        Palette.theme = .one
        #expect(!store.isKnown(source))
        Palette.theme = .gruvbox
        #expect(store.diagram(for: source) != nil)
    }
}
