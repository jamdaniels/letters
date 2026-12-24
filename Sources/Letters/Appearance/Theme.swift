import Cocoa
import LettersCore

enum Palette {
    private static func srgb(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    /// Resolves per appearance; the high-contrast variants apply when Increase Contrast is on.
    private static func dynamic(light: NSColor, dark: NSColor, highContrastLight: NSColor? = nil, highContrastDark: NSColor? = nil) -> NSColor {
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

    /// Over the sidebar's glass, to keep its text readable on any desktop, and over the title bar's blur.
    static let glassTint = dynamic(
        light: srgb(0xFAF9F7, alpha: 0.7),
        dark: srgb(0x1E1F22, alpha: 0.7),
        highContrastLight: srgb(0xFAF9F7, alpha: 0.9),
        highContrastDark: srgb(0x1E1F22, alpha: 0.9)
    )

    /// Fill of flat buttons and selected files.
    static let tabTrack = dynamic(
        light: NSColor(white: 0, alpha: 0.06),
        dark: NSColor(white: 1, alpha: 0.07),
        highContrastLight: NSColor(white: 0, alpha: 0.12),
        highContrastDark: NSColor(white: 1, alpha: 0.14)
    )
    /// Fill of the active tab and of flat buttons under the mouse.
    static let tabTrackHover = dynamic(
        light: NSColor(white: 0, alpha: 0.1),
        dark: NSColor(white: 1, alpha: 0.12),
        highContrastLight: NSColor(white: 0, alpha: 0.18),
        highContrastDark: NSColor(white: 1, alpha: 0.2)
    )
    /// A dragged tab. Opaque, so the tabs under it don't show through.
    static let tabRaised = dynamic(light: srgb(0xFFFFFF), dark: srgb(0x4E5053), highContrastDark: srgb(0x6D6E71))
    static let tabRaisedBorder = dynamic(
        light: NSColor(white: 0, alpha: 0.1),
        dark: NSColor(white: 1, alpha: 0.1),
        highContrastLight: NSColor(white: 0, alpha: 0.3),
        highContrastDark: NSColor(white: 1, alpha: 0.3)
    )
    static let tabHover = dynamic(
        light: NSColor(white: 0, alpha: 0.04),
        dark: NSColor(white: 1, alpha: 0.055),
        highContrastLight: NSColor(white: 0, alpha: 0.08),
        highContrastDark: NSColor(white: 1, alpha: 0.11)
    )

    // Contrast against `bg`: textSecondary 5.3 / 6.1, textMuted 4.9, placeholder 4.55 (≥ 7 with Increase Contrast).
    static let text = dynamic(light: srgb(0x1F2024), dark: srgb(0xE8EAEE))
    static let textSecondary = dynamic(
        light: srgb(0x656870), dark: srgb(0x9A9EA7),
        highContrastLight: srgb(0x47494F), highContrastDark: srgb(0xB8BAC1)
    )
    static let textMuted = dynamic(
        light: srgb(0x6A6D76), dark: srgb(0x898C95),
        highContrastLight: srgb(0x4F5158), highContrastDark: srgb(0xADAFB5)
    )
    static let placeholder = dynamic(
        light: srgb(0x6E727D), dark: srgb(0x838790),
        highContrastLight: srgb(0x52555D), highContrastDark: srgb(0xA6A9B0)
    )

    static let accent = NSColor.controlAccentColor

    static let findMatch = dynamic(
        light: srgb(0xFACC15, alpha: 0.38),
        dark: srgb(0xEAB308, alpha: 0.24)
    )
    static let findActive = dynamic(
        light: srgb(0xF59E0B, alpha: 0.55),
        dark: srgb(0xF59E0B, alpha: 0.48)
    )

    /// Behind code in Markdown.
    static let codeFill = dynamic(
        light: NSColor(white: 0, alpha: 0.04),
        dark: NSColor(white: 1, alpha: 0.05),
        highContrastLight: NSColor(white: 0, alpha: 0.08),
        highContrastDark: NSColor(white: 1, alpha: 0.1)
    )
    /// The sidebar's edge, and table rows, quotes and rules in Markdown.
    static let hairline = dynamic(
        light: NSColor(white: 0, alpha: 0.1),
        dark: NSColor(white: 1, alpha: 0.12),
        highContrastLight: NSColor(white: 0, alpha: 0.35),
        highContrastDark: NSColor(white: 1, alpha: 0.35)
    )
    /// The sidebar's edge under the mouse.
    static let hairlineHover = dynamic(
        light: NSColor(white: 0, alpha: 0.22),
        dark: NSColor(white: 1, alpha: 0.26),
        highContrastLight: NSColor(white: 0, alpha: 0.55),
        highContrastDark: NSColor(white: 1, alpha: 0.55)
    )

    // Code: a few muted hues, all at least 4.5 against `bg`; everything else keeps the text color.
    static let codeKeyword = dynamic(light: srgb(0x8A4A6C), dark: srgb(0xCBA3BA))
    static let codeString = dynamic(light: srgb(0x526C3D), dark: srgb(0xAABD92))
    static let codeNumber = dynamic(light: srgb(0x95572B), dark: srgb(0xD4A985))
    static let codeType = dynamic(light: srgb(0x3D6080), dark: srgb(0x97B4CD))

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
    static func centeredSymbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, side: CGFloat, label: String) -> NSImage? {
        let symbol = symbol(name, pointSize: pointSize, weight: weight, label: label)
        guard let symbol, let (bitmap, center) = symbol.renderedWithVisibleCenter() else { return symbol }
        let rect = NSRect(origin: NSPoint(x: side / 2 - center.x, y: side / 2 - center.y), size: symbol.size)
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.interpolationQuality = .high
            context.draw(bitmap, in: rect)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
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

extension NSButton {
    /// Native SF Symbol button with a hover-only accessory bezel.
    static func makeSymbolButton(
        symbolName: String,
        pointSize: CGFloat = 13,
        weight: NSFont.Weight = .regular,
        tooltip: String,
        target: AnyObject?,
        action: Selector?
    ) -> NSButton {
        let button = NSButton(frame: .zero)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = true
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.imagePosition = .imageOnly
        button.toolTip = tooltip
        button.target = target
        button.action = action
        button.image = .symbol(symbolName, pointSize: pointSize, weight: weight, label: tooltip)
        button.contentTintColor = Palette.textSecondary
        return button
    }
}

extension NSTextField {
    /// Whether the field's editor is the window's first responder, i.e. the user is typing in it.
    var isBeingEdited: Bool {
        guard let editor = currentEditor() else { return false }
        return window?.firstResponder === editor
    }
}
