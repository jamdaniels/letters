import Cocoa
import LettersCore
import SwaTex
import SwaTexRender

/// A formula in the text, set on its baseline. It is drawn as shapes, in the color of the current appearance.
final class MathCell: NSTextAttachmentCell {
    /// KaTeX's fonts are smaller than others of the same size.
    private static let fontScale: CGFloat = 1.2
    /// Larger formulas aren't meant to be read.
    private static let maxSize: CGFloat = 20_000

    private nonisolated let math: MarkdownMath
    private nonisolated let color: NSColor
    private nonisolated let options: RenderOptions
    private nonisolated let metrics: RenderMetrics

    /// Nil if the formula can't be read.
    init?(_ math: MarkdownMath, font: NSFont, color: NSColor) {
        let options = RenderOptions(fontSize: font.pointSize * Self.fontScale, padding: 0)
        guard let list = Self.displayList(math, color: .black), !list.items.isEmpty else { return nil }
        let metrics = DisplayListRenderer.metrics(for: list, options: options)
        guard metrics.width < Self.maxSize, metrics.height < Self.maxSize else { return nil }
        (self.math, self.color, self.options, self.metrics) = (math, color, options, metrics)
        super.init(textCell: "")
        setAccessibilityLabel(math.latex)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    private nonisolated static func displayList(_ math: MarkdownMath, color: SwaTex.Color) -> DisplayList? {
        try? SwaTexEngine.displayList(for: math.latex, style: math.isDisplay ? .display : .text, color: color, cache: .shared)
    }

    private nonisolated func frame(scale: CGFloat) -> NSRect {
        NSRect(x: 0, y: (metrics.baseline - metrics.height) * scale, width: (metrics.width * scale).rounded(.up), height: metrics.height * scale)
    }

    override nonisolated func cellSize() -> NSSize { frame(scale: 1).size }

    /// Formulas wider than the text shrink to its width.
    override nonisolated func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect, glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        frame(scale: min(1, max(1, lineFrag.width) / (metrics.width + 1)))
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        guard let context = NSGraphicsContext.current, let rgb = color.usingColorSpace(.sRGB),
              let list = Self.displayList(math, color: SwaTex.Color(
                  r: Float(rgb.redComponent), g: Float(rgb.greenComponent), b: Float(rgb.blueComponent), a: Float(rgb.alphaComponent)
              )) else { return }
        let cg = context.cgContext
        cg.saveGState()
        defer { cg.restoreGState() }
        // SwaTex draws from the bottom left.
        cg.translateBy(x: cellFrame.minX, y: context.isFlipped ? cellFrame.maxY : cellFrame.minY)
        let scale = cellFrame.height / metrics.height
        cg.scaleBy(x: scale, y: context.isFlipped ? -scale : scale)
        DisplayListRenderer.draw(list, in: cg, options: options)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int, layoutManager: NSLayoutManager) {
        draw(withFrame: cellFrame, in: controlView)
    }
}
