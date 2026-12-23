import AppKit
import LettersCore
import Testing
@testable import Letters

@MainActor
struct FontResolverTests {
    @Test func presetsAndInstalledCustomFonts() {
        let sans = FontResolver.resolve(settings: Settings(fontSize: 15, fontPreset: .sans, customFont: ""))
        #expect(!sans.matchedCustomFamily)
        #expect(sans.font.pointSize == 15)

        let mono = FontResolver.resolve(settings: Settings(fontSize: 16, fontPreset: .mono, customFont: ""))
        #expect(!mono.matchedCustomFamily)
        #expect(mono.font.pointSize == 16)

        let serif = FontResolver.resolve(settings: Settings(fontSize: 18, fontPreset: .serif, customFont: ""))
        #expect(serif.font.pointSize == 18)

        let menlo = FontResolver.resolve(settings: Settings(fontSize: 14, fontPreset: .sans, customFont: "menlo"))
        #expect(menlo.matchedCustomFamily)
        #expect(menlo.font.familyName == "Menlo")
        #expect(menlo.font.pointSize == 14)

        let georgia = FontResolver.resolve(settings: Settings(fontSize: 17, fontPreset: .sans, customFont: "Georgia"))
        #expect(georgia.matchedCustomFamily)
        #expect(georgia.font.familyName == "Georgia")

        let stack = FontResolver.resolve(settings: Settings(fontSize: 15, fontPreset: .sans, customFont: "NonExistentFont999, Menlo"))
        #expect(stack.matchedCustomFamily)
        #expect(stack.font.familyName == "Menlo")

        // "PT" is no font itself; the preset picks PT Sans / PT Mono / PT Serif (all bundled with macOS).
        for (preset, family) in [(FontPreset.sans, "PT Sans"), (.mono, "PT Mono"), (.serif, "PT Serif")] {
            let variant = FontResolver.resolve(settings: Settings(fontSize: 15, fontPreset: preset, customFont: "PT"))
            #expect(variant.matchedCustomFamily)
            #expect(variant.font.familyName == family)
        }

        let unknown = FontResolver.resolve(settings: Settings(fontSize: 20, fontPreset: .mono, customFont: "TotallyMissingFontFamily_XYZ"))
        #expect(!unknown.matchedCustomFamily)
        #expect(unknown.font.pointSize == 20)
    }
}
