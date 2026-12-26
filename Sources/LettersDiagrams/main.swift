import Cocoa
import LettersCore
import MermaidRender

if CommandLine.arguments.dropFirst().first == DiagramHelper.argument { drawDiagram() }
runService()

// MARK: - Drawing one diagram

func drawDiagram() -> Never {
    // Ends quietly instead of leaving a crash report.
    for signal in [SIGTRAP, SIGILL, SIGABRT, SIGSEGV, SIGBUS, SIGFPE, SIGXCPU] { Darwin.signal(signal) { _ in _exit(1) } }
    var limit = rlimit(rlim_cur: rlim_t(DiagramHelper.timeout), rlim_max: rlim_t(DiagramHelper.timeout) + 1)
    setrlimit(RLIMIT_CPU, &limit)
    guard let input = try? FileHandle.standardInput.readToEnd(),
          let request = try? PropertyListDecoder().decode(DiagramHelper.Request.self, from: input),
          let light = pdf(request.source, request.light, isDark: false), let dark = pdf(request.source, request.dark, isDark: true),
          let output = try? PropertyListEncoder().encode(DiagramHelper.Drawing(light: light, dark: dark)),
          (try? FileHandle.standardOutput.write(contentsOf: output)) != nil else { exit(1) }
    exit(0)
}

func pdf(_ source: String, _ colors: DiagramHelper.Colors, isDark: Bool) -> Data? {
    func color(_ parts: [Double]) -> NSColor {
        parts.count == 4 ? NSColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: parts[3]) : .black
    }
    let theme = DiagramTheme(
        ink: color(colors.text), secondaryTextColor: color(colors.secondaryText), tertiaryTextColor: color(colors.mutedText),
        canvas: color(colors.background), accent: color(colors.accent), hairline: color(colors.line), prefersDark: isDark
    )
    return MermaidRenderer.pdfData(source: source, theme: theme)
}

// MARK: - The service of the Quick Look extension

func runService() -> Never {
    let listener = NSXPCListener.service()
    let delegate = PreviewService()
    listener.delegate = delegate
    withExtendedLifetime(delegate) { listener.resume() }
    exit(0)
}

final class PreviewService: NSObject, NSXPCListenerDelegate, PreviewServing {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: (any PreviewServing).self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func draw(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) {
        guard let executable = Bundle.main.executableURL else { return reply(nil) }
        Task { reply(await DiagramHelper.run(executable, input: request)) }
    }

    func open(_ url: URL) {
        Task { @MainActor in
            guard url.isFileURL else {
                if ["http", "https", "mailto"].contains(url.scheme?.lowercased()) { NSWorkspace.shared.open(url) }
                return
            }
            // In the app around the extension, never in one that could run the file.
            let folders = sequence(first: Bundle.main.bundleURL) { $0.pathComponents.count > 1 ? $0.deletingLastPathComponent() : nil }
            guard let app = folders.first(where: { $0.pathExtension == "app" }) else { return }
            _ = try? await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
