import Cocoa
import ImageIO
import LettersCore
import MermaidRender

switch CommandLine.arguments.dropFirst().first {
case DiagramHelper.argument: drawDiagram()
case DiagramHelper.pictureArgument: drawPicture()
default: runService()
}

// MARK: - Drawing one diagram or image

func limitProcess() {
    // Ends quietly instead of leaving a crash report.
    for signal in [SIGTRAP, SIGILL, SIGABRT, SIGSEGV, SIGBUS, SIGFPE, SIGXCPU] { Darwin.signal(signal) { _ in _exit(1) } }
    var limit = rlimit(rlim_cur: rlim_t(DiagramHelper.timeout), rlim_max: rlim_t(DiagramHelper.timeout) + 1)
    setrlimit(RLIMIT_CPU, &limit)
    guard enterSandbox() else { exit(1) }
    // macOS has no limit for the memory of a process, and a tiny SVG can fill gigabytes in seconds.
    Thread.detachNewThread {
        while usedMemory() < DiagramHelper.maxMemory { usleep(5000) }
        _exit(1)
    }
}

func usedMemory() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : .max
}

/// Leaves the process only what drawing needs: the system's own files and fonts.
func enterSandbox() -> Bool {
    let profile = """
    (version 1)
    (deny default)
    (allow file-read* (literal "/") (subpath "/System") (subpath "/usr/lib") (subpath "/usr/share") (subpath "/Library/Fonts") (subpath "/private/var/db/timezone"))
    (allow file-read-metadata)
    (allow sysctl-read)
    (allow mach-lookup (global-name "com.apple.fonts") (global-name "com.apple.FontObjectsServer"))
    """
    // Marked as deprecated without a replacement for programs that aren't apps; the system's own tools use it.
    typealias Function = @convention(c) (UnsafePointer<CChar>, UInt64, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_init") else { return false }
    return unsafeBitCast(symbol, to: Function.self)(profile, 0, nil) == 0
}

func drawDiagram() -> Never {
    limitProcess()
    guard let input = try? FileHandle.standardInput.readToEnd(),
          let request = try? PropertyListDecoder().decode(DiagramHelper.Request.self, from: input),
          let light = pdf(request.source, request.light, isDark: false), let dark = pdf(request.source, request.dark, isDark: true),
          let output = try? PropertyListEncoder().encode(DiagramHelper.Drawing(light: light, dark: dark)),
          (try? FileHandle.standardOutput.write(contentsOf: output)) != nil else { exit(1) }
    exit(0)
}

func drawPicture() -> Never {
    limitProcess()
    let arguments = CommandLine.arguments.dropFirst(2)
    let maxPixels = min(arguments.first.flatMap { Int($0) } ?? DiagramHelper.maxPixels, DiagramHelper.maxPixels)
    let anyFormat = arguments.contains(DiagramHelper.anyFormatArgument)
    guard maxPixels > 0, let input = try? FileHandle.standardInput.readToEnd(),
          let picture = bitmapPicture(input, maxPixels: maxPixels, anyFormat: anyFormat) ?? vectorPicture(input, maxPixels: maxPixels, anyFormat: anyFormat),
          let output = try? PropertyListEncoder().encode(picture),
          (try? FileHandle.standardOutput.write(contentsOf: output)) != nil else { exit(1) }
    exit(0)
}

func bitmapPicture(_ data: Data, maxPixels: Int, anyFormat: Bool) -> DiagramHelper.Picture? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source) as String? else { return nil }
    // The usual formats of the web. AVIF and HEIC need a system service outside the sandbox; the rest are rare, and more to attack.
    guard anyFormat || ["public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp", "com.microsoft.bmp", "com.microsoft.ico"].contains(type) else { exit(1) }
    // `vectorPicture` draws these.
    guard type != "com.adobe.pdf" else { return nil }
    // A tiny file can have more pixels than there is memory.
    guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Double, let height = properties[kCGImagePropertyPixelHeight] as? Double,
          width * height <= 100_000_000 else { exit(1) }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixels,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
          var size = NSImage(data: data)?.size, size.width > 0, size.height > 0,
          let bitmap = bitmap(width: image.width, height: image.height, draw: { $0.draw(image, in: $1) }) else { return nil }
    // Photos taken in portrait are often stored lying down.
    if (size.width > size.height) != (image.width > image.height) { size = NSSize(width: size.height, height: size.width) }
    return DiagramHelper.Picture(width: size.width, height: size.height, bitmaps: [bitmap])
}

func vectorPicture(_ data: Data, maxPixels: Int, anyFormat: Bool) -> DiagramHelper.Picture? {
    guard data.range(of: Data("<svg".utf8)) != nil || (anyFormat && data.starts(with: Data("%PDF".utf8))), let image = NSImage(data: data), case let size = image.size, 1...10_000 ~= size.width, 1...10_000 ~= size.height else { return nil }
    // Twice its size for most screens, and larger for images that are shown wider than they are.
    let (longest, largest) = (max(size.width, size.height), CGFloat(maxPixels))
    let bitmaps = Set([min(longest * 2, largest), min(max(longest * 2, 1600), largest)]).sorted().compactMap { length in
        bitmap(width: max(1, Int((size.width * length / longest).rounded())), height: max(1, Int((size.height * length / longest).rounded()))) { context, frame in
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: frame)
        }
    }
    return bitmaps.isEmpty ? nil : DiagramHelper.Picture(width: size.width, height: size.height, bitmaps: bitmaps)
}

func bitmap(width: Int, height: Int, draw: (CGContext, CGRect) -> Void) -> DiagramHelper.Picture.Bitmap? {
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    draw(context, CGRect(x: 0, y: 0, width: width, height: height))
    guard let pixels = context.data else { return nil }
    return DiagramHelper.Picture.Bitmap(width: width, height: height, pixels: Data(bytes: pixels, count: width * height * 4))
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

    func drawPicture(_ file: Data, maxPixels: Int, reply: @escaping @Sendable (Data?) -> Void) {
        guard let executable = Bundle.main.executableURL else { return reply(nil) }
        Task { reply(await DiagramHelper.run(executable, arguments: DiagramHelper.pictureArguments(maxPixels: maxPixels, anyFormat: true), input: file)) }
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
