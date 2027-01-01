import Cocoa
import LettersCore

extension DiagramHelper {
    /// Inside the Quick Look extension's service in the app, or next to the program when it was started without the app.
    static let executable: URL = {
        let inApp = Bundle.main.bundleURL.appending(path: "Contents/PlugIns/LettersPreview.appex/Contents/XPCServices/LettersDiagrams.xpc/Contents/MacOS/LettersDiagrams")
        if FileManager.default.isExecutableFile(atPath: inApp.path) { return inApp }
        return (Bundle.main.executableURL ?? inApp).deletingLastPathComponent().appending(path: "LettersDiagrams")
    }()

    static func request(for source: String) -> Request {
        func colors(_ name: NSAppearance.Name) -> Colors {
            let appearance = NSAppearance(named: name) ?? NSAppearance.currentDrawing()
            func parts(_ color: NSColor) -> [Double] {
                guard let color = NSColor(cgColor: Palette.cgColor(color, for: appearance))?.usingColorSpace(.sRGB) else { return [] }
                return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent].map(Double.init)
            }
            return Colors(
                text: parts(Palette.text), secondaryText: parts(Palette.textSecondary), mutedText: parts(Palette.textMuted),
                background: parts(Palette.bg), accent: parts(Palette.accent), line: parts(Palette.hairline)
            )
        }
        return Request(source: source, light: colors(.aqua), dark: colors(.darkAqua))
    }
}

/// The diagrams drawn so far, by their source and theme.
@MainActor
final class DiagramStore {
    static let shared = DiagramStore()
    private static let maxCount = 200
    private static let maxProcesses = 4

    struct Diagram {
        var light: NSImage
        var dark: NSImage
    }

    var executable = DiagramHelper.executable
    private struct Key: Hashable {
        let source: String
        var theme = Palette.theme
    }

    /// Nil for sources that can't be drawn.
    private var diagrams: [Key: Diagram?] = [:]
    private var order: [Key] = []

    func isKnown(_ source: String) -> Bool { diagrams[Key(source: source)] != nil }
    func diagram(for source: String) -> Diagram? { diagrams[Key(source: source)] ?? nil }

    /// Draws the diagrams that aren't there yet. Keeps all `sources` in the cache.
    func load(_ sources: [String]) async {
        let executable = executable
        let keep = Set(sources.map { Key(source: $0) })
        // With the colors of now: the theme can change meanwhile.
        var rest = keep.filter { diagrams[$0] == nil }.map { (key: $0, request: DiagramHelper.request(for: $0.source)) }
        if diagrams.count + rest.count > Self.maxCount {
            var excess = diagrams.count + rest.count - Self.maxCount
            order.removeAll { key in
                guard excess > 0, !keep.contains(key) else { return false }
                diagrams.removeValue(forKey: key)
                excess -= 1
                return true
            }
        }
        await withTaskGroup(of: (Key, DiagramHelper.Drawing?).self) { group in
            func startNext() {
                guard !Task.isCancelled, let (key, request) = rest.popLast() else { return }
                group.addTask {
                    (key, PreviewExtension.isRunning ? await PreviewService.draw(request) : await DiagramHelper.draw(request, with: executable))
                }
            }
            for _ in 0..<Self.maxProcesses { startNext() }
            for await (key, drawing) in group {
                if diagrams[key] == nil { order.append(key) }
                diagrams[key] = .some(drawing.flatMap { drawing in
                    guard let light = NSImage(data: drawing.light), let dark = NSImage(data: drawing.dark), light.size.width > 0, light.size.height > 0 else { return nil }
                    return Diagram(light: light, dark: dark)
                })
                startNext()
            }
        }
    }
}

/// A diagram no wider than the text, its labels about the size of the text.
final class DiagramCell: NSTextAttachmentCell {
    /// Reading font size at which a diagram has its own size.
    private static let naturalFontSize: CGFloat = 13

    private let diagram: DiagramStore.Diagram
    private nonisolated let size: NSSize

    init(_ diagram: DiagramStore.Diagram, fontSize: CGFloat) {
        self.diagram = diagram
        let scale = fontSize / Self.naturalFontSize
        size = NSSize(width: diagram.light.size.width * scale, height: diagram.light.size.height * scale)
        super.init(imageCell: nil)
        setAccessibilityLabel("Diagram")
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    override nonisolated func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect, glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let scale = min(1, max(1, lineFrag.width - position.x) / size.width)
        return NSRect(x: 0, y: 0, width: (size.width * scale).rounded(.down), height: (size.height * scale).rounded())
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let isDark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (isDark ? diagram.dark : diagram.light).draw(in: cellFrame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
