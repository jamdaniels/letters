import Cocoa
import LettersCore

enum Palette {
    /// The colors below look it up whenever they are drawn, so text and views that have them only need to be drawn again.
    nonisolated(unsafe) static var theme = ColorTheme.default

    static func srgb(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    /// Resolves per appearance; the high-contrast variants apply when Increase Contrast is on.
    private static func dynamic(_ color: @escaping @Sendable (_ isDark: Bool, _ isHighContrast: Bool) -> NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua?: color(true, false)
            case .accessibilityHighContrastDarkAqua?: color(true, true)
            case .accessibilityHighContrastAqua?: color(false, true)
            default: color(false, false)
            }
        }
    }

    /// A color of the current theme.
    private static func themed(
        _ color: KeyPath<ThemeColors, UInt32> & Sendable, highContrast: KeyPath<ThemeColors, UInt32> & Sendable,
        alpha: CGFloat = 1, highContrastAlpha: CGFloat = 1
    ) -> NSColor {
        dynamic { isDark, isHighContrast in
            let colors = theme.colors(isDark: isDark)
            return srgb(colors[keyPath: isHighContrast ? highContrast : color], alpha: isHighContrast ? highContrastAlpha : alpha)
        }
    }

    private static func themed(_ color: KeyPath<ThemeColors, UInt32> & Sendable) -> NSColor { themed(color, highContrast: color) }

    /// Black in light mode, white in dark mode.
    private static func overlay(light: CGFloat, dark: CGFloat, highContrastLight: CGFloat, highContrastDark: CGFloat) -> NSColor {
        dynamic { isDark, isHighContrast in
            NSColor(white: isDark ? 1 : 0, alpha: isDark ? isHighContrast ? highContrastDark : dark : isHighContrast ? highContrastLight : light)
        }
    }

    static let bg = themed(\.bg)

    /// Over the sidebar's glass, to keep its text readable on any desktop, and over the title bar's blur.
    static let glassTint = themed(\.bg, highContrast: \.bg, alpha: 0.7, highContrastAlpha: 0.9)

    /// Fill of flat buttons and selected files.
    static let tabTrack = overlay(light: 0.06, dark: 0.07, highContrastLight: 0.12, highContrastDark: 0.14)
    /// Fill of the active tab and of flat buttons under the mouse.
    static let tabTrackHover = overlay(light: 0.1, dark: 0.12, highContrastLight: 0.18, highContrastDark: 0.2)
    /// A dragged tab. Opaque, so the tabs under it don't show through.
    static let tabRaised = themed(\.raised, highContrast: \.highContrastRaised)
    static let tabRaisedBorder = overlay(light: 0.1, dark: 0.1, highContrastLight: 0.3, highContrastDark: 0.3)
    static let tabHover = overlay(light: 0.04, dark: 0.055, highContrastLight: 0.08, highContrastDark: 0.11)

    static let text = themed(\.text.primary, highContrast: \.highContrastText.primary)
    static let textSecondary = themed(\.text.secondary, highContrast: \.highContrastText.secondary)
    static let textMuted = themed(\.text.muted, highContrast: \.highContrastText.muted)
    static let placeholder = themed(\.text.placeholder, highContrast: \.highContrastText.placeholder)

    /// In a field on glass that isn't vibrant, as light or dark as vibrant text.
    static let glassPlaceholder = overlay(light: 0.54, dark: 0.62, highContrastLight: 0.75, highContrastDark: 0.9)

    static let accent = NSColor.controlAccentColor

    static let findMatch = dynamic { isDark, _ in isDark ? srgb(0xEAB308, alpha: 0.24) : srgb(0xFACC15, alpha: 0.38) }
    static let findActive = dynamic { isDark, _ in srgb(0xF59E0B, alpha: isDark ? 0.48 : 0.55) }

    /// Behind code in Markdown.
    static let codeFill = overlay(light: 0.04, dark: 0.05, highContrastLight: 0.08, highContrastDark: 0.1)
    /// The sidebar's edge, and table rows, quotes and rules in Markdown.
    static let hairline = overlay(light: 0.1, dark: 0.12, highContrastLight: 0.35, highContrastDark: 0.35)
    /// The sidebar's edge under the mouse.
    static let hairlineHover = overlay(light: 0.22, dark: 0.26, highContrastLight: 0.55, highContrastDark: 0.55)

    static let codeKeyword = themed(\.keyword)
    static let codeString = themed(\.string)
    static let codeNumber = themed(\.number)
    static let codeType = themed(\.type)

    static let dangerText = NSColor.systemRed

    static func cgColor(_ color: NSColor, for appearance: NSAppearance) -> CGColor {
        var resolved = NSColor.clear.cgColor
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.cgColor
        }
        return resolved
    }

    static func appearance(for pref: ThemePref) -> NSAppearance? {
        switch pref {
        case .auto: return nil
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        }
    }
}

extension NSImage {
    static func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, label: String? = nil) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: label)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight))
    }

    /// A symmetric symbol whose visible shape is exactly centered in a square of `side` points. A symbol's own canvas
    /// is rounded up to whole points and its drawing snaps to pixels, which leaves small shapes visibly off-center in
    /// a tight button. So it is rendered once at high resolution, measured, and drawn from that.
    static func centeredSymbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, side: CGFloat) -> NSImage? {
        let symbol = symbol(name, pointSize: pointSize, weight: weight)
        guard let symbol, let (bitmap, center) = symbol.renderedWithVisibleCenter() else { return symbol }
        let rect = NSRect(origin: NSPoint(x: side / 2 - center.x, y: side / 2 - center.y), size: symbol.size)
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.interpolationQuality = .high
            context.draw(bitmap, in: rect)
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The image at 8x and the center of its visible pixels (weighted by opacity), from the bottom left in points.
    private func renderedWithVisibleCenter() -> (CGImage, NSPoint)? {
        let scale: CGFloat = 8
        let (width, height) = (Int((size.width * scale).rounded()), Int((size.height * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let data = context.data else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()

        let pixels = data.assumingMemoryBound(to: UInt8.self)  // RGBA, rows from the top
        var (x, y, total) = (0.0, 0.0, 0.0)
        for row in 0..<height {
            for column in 0..<width {
                let opacity = Double(pixels[(row * width + column) * 4 + 3])
                x += opacity * (Double(column) + 0.5)
                y += opacity * (Double(height - row) - 0.5)
                total += opacity
            }
        }
        guard total > 0, let bitmap = context.makeImage() else { return nil }
        return (bitmap, NSPoint(x: x / total / scale, y: y / total / scale))
    }
}

extension NSTextField {
    /// Whether the field's editor is the window's first responder, i.e. the user is typing in it.
    var isBeingEdited: Bool {
        guard let editor = currentEditor() else { return false }
        return window?.firstResponder === editor
    }
}
