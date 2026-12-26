import Cocoa
import MermaidRender

/// Draws a Mermaid diagram in a process of its own: Letters starts itself with this argument, writes the source to it
/// and reads the drawing. Some malformed diagrams crash MermaidKit, which would take unsaved edits along.
enum DiagramHelper {
    static let argument = "--draw-diagram"
    /// Longer sources and slower drawings are shown as text.
    static let maxLength = 50_000
    static let timeout: TimeInterval = 5

    /// The diagram as a PDF for each appearance.
    struct Drawing: Codable, Sendable {
        var light: Data
        var dark: Data
    }

    // MARK: - In the helper

    static func run() -> Never {
        // Ends quietly instead of leaving a crash report.
        for signal in [SIGTRAP, SIGILL, SIGABRT, SIGSEGV, SIGBUS, SIGFPE, SIGXCPU] { Darwin.signal(signal) { _ in _exit(1) } }
        var limit = rlimit(rlim_cur: rlim_t(timeout), rlim_max: rlim_t(timeout) + 1)
        setrlimit(RLIMIT_CPU, &limit)
        guard let input = try? FileHandle.standardInput.readToEnd(), let source = String(data: input, encoding: .utf8),
              let light = draw(source, .aqua), let dark = draw(source, .darkAqua),
              let output = try? PropertyListEncoder().encode(Drawing(light: light, dark: dark)),
              (try? FileHandle.standardOutput.write(contentsOf: output)) != nil else { exit(1) }
        exit(0)
    }

    private static func draw(_ source: String, _ name: NSAppearance.Name) -> Data? {
        guard let appearance = NSAppearance(named: name) else { return nil }
        func color(_ color: NSColor) -> NSColor { NSColor(cgColor: Palette.cgColor(color, for: appearance)) ?? color }
        let theme = DiagramTheme(
            ink: color(Palette.text), secondaryTextColor: color(Palette.textSecondary), tertiaryTextColor: color(Palette.textMuted),
            canvas: color(Palette.bg), accent: color(Palette.accent), hairline: color(Palette.hairline), prefersDark: name == .darkAqua
        )
        return MermaidRenderer.pdfData(source: source, theme: theme)
    }

    // MARK: - In the app

    /// Nil if the source isn't a diagram, or can't be drawn.
    static func draw(_ source: String, with executable: URL) async -> Drawing? {
        guard source.utf8.count <= maxLength else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: start(executable, source: source)) }
        }
    }

    private static func start(_ executable: URL, source: String) -> Drawing? {
        let process = Process()
        let (input, output) = (Pipe(), Pipe())
        process.executableURL = executable
        process.arguments = [argument]
        (process.standardInput, process.standardOutput, process.standardError) = (input, output, FileHandle.nullDevice)
        // A helper that is gone must not end the app when it writes to it.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard (try? process.run()) != nil else { return nil }
        let id = process.processIdentifier
        let watchdog = DispatchWorkItem { kill(id, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        try? input.fileHandleForWriting.write(contentsOf: Data(source.utf8))
        try? input.fileHandleForWriting.close()
        let data = try? output.fileHandleForReading.readToEnd()
        watchdog.cancel()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let data else { return nil }
        return try? PropertyListDecoder().decode(Drawing.self, from: data)
    }
}

/// The diagrams drawn so far, by their source.
@MainActor
final class DiagramStore {
    static let shared = DiagramStore()
    private static let maxCount = 200
    private static let maxProcesses = 4

    struct Diagram {
        var light: NSImage
        var dark: NSImage
    }

    var draw: @Sendable (String) async -> DiagramHelper.Drawing? = { source in
        guard !PreviewExtension.isRunning else { return await PreviewService.draw(source) }
        guard let executable = Bundle.main.executableURL else { return nil }
        return await DiagramHelper.draw(source, with: executable)
    }
    /// Nil for sources that can't be drawn.
    private var diagrams: [String: Diagram?] = [:]

    func isKnown(_ source: String) -> Bool { diagrams[source] != nil }
    func diagram(for source: String) -> Diagram? { diagrams[source] ?? nil }

    /// Draws the diagrams that aren't there yet.
    func load(_ sources: [String]) async {
        let draw = draw
        var rest = Set(sources.filter { !isKnown($0) })
        if diagrams.count + rest.count > Self.maxCount { diagrams = diagrams.filter { sources.contains($0.key) } }
        await withTaskGroup(of: (String, DiagramHelper.Drawing?).self) { group in
            func startNext() {
                guard !Task.isCancelled, let source = rest.popFirst() else { return }
                group.addTask { (source, await draw(source)) }
            }
            for _ in 0..<Self.maxProcesses { startNext() }
            for await (source, drawing) in group {
                diagrams[source] = .some(drawing.flatMap { drawing in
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

    override nonisolated func cellSize() -> NSSize { size }

    override nonisolated func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect, glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let scale = min(1, max(1, lineFrag.width - position.x) / size.width)
        return NSRect(x: 0, y: 0, width: (size.width * scale).rounded(.down), height: (size.height * scale).rounded())
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let isDark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (isDark ? diagram.dark : diagram.light).draw(in: cellFrame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}
