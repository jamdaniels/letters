import Foundation

/// Draws Mermaid diagrams in a process of its own, the program `LettersDiagrams`: some malformed diagrams crash MermaidKit,
/// which would take unsaved edits along. It also decodes the images from the web, because files made for it can take
/// forever or attack the decoder. The process can't reach the network, the user's files or other programs.
public enum DiagramHelper {
    /// Makes the program draw one diagram: it reads a `Request` and writes a `Drawing`. Without it, it is the service of the
    /// Quick Look extension.
    public static let argument = "--draw-diagram"
    /// Makes it decode one image, a bitmap or an SVG: it reads the file and writes a `Picture`.
    public static let pictureArgument = "--draw-picture"
    /// Longer sources and slower drawings are shown as text.
    public static let maxLength = 50_000
    public static let timeout: TimeInterval = 5

    /// Colors as red, green, blue and opacity.
    public struct Colors: Codable, Sendable {
        public var text, secondaryText, mutedText, background, accent, line: [Double]

        public init(text: [Double], secondaryText: [Double], mutedText: [Double], background: [Double], accent: [Double], line: [Double]) {
            (self.text, self.secondaryText, self.mutedText) = (text, secondaryText, mutedText)
            (self.background, self.accent, self.line) = (background, accent, line)
        }
    }

    public struct Request: Codable, Sendable {
        public var source: String
        public var light: Colors
        public var dark: Colors

        public init(source: String, light: Colors, dark: Colors) {
            (self.source, self.light, self.dark) = (source, light, dark)
        }
    }

    /// The diagram as a PDF for each appearance.
    public struct Drawing: Codable, Sendable {
        public var light: Data
        public var dark: Data

        public init(light: Data, dark: Data) {
            (self.light, self.dark) = (light, dark)
        }
    }

    /// An image as plain pixels, so that nothing is left to decode: RGBA with premultiplied alpha in Display P3. SVGs have
    /// two sizes, to be sharp when they are shown larger than they are.
    public struct Picture: Codable, Sendable {
        public struct Bitmap: Codable, Sendable {
            public var width, height: Int
            public var pixels: Data

            public init(width: Int, height: Int, pixels: Data) {
                (self.width, self.height, self.pixels) = (width, height, pixels)
            }
        }

        public var width, height: Double
        public var bitmaps: [Bitmap]

        public init(width: Double, height: Double, bitmaps: [Bitmap]) {
            (self.width, self.height, self.bitmaps) = (width, height, bitmaps)
        }
    }

    /// Larger bitmaps are scaled down; no text column is that wide.
    public static let maxPixels = 3000

    /// Nil if the file isn't an image, or can't be drawn in time.
    public static func drawPicture(_ file: Data, with executable: URL) async -> Picture? {
        let output = await run(executable, argument: pictureArgument, input: file)
        return output.flatMap { try? PropertyListDecoder().decode(Picture.self, from: $0) }
    }

    /// Nil if the source isn't a diagram, or can't be drawn.
    public static func draw(_ request: Request, with executable: URL) async -> Drawing? {
        guard request.source.utf8.count <= maxLength, let input = try? PropertyListEncoder().encode(request) else { return nil }
        let output = await run(executable, input: input)
        return output.flatMap { try? PropertyListDecoder().decode(Drawing.self, from: $0) }
    }

    /// What the helper writes, or nil if it fails.
    public static func run(_ executable: URL, argument: String = argument, input: Data) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: start(executable, argument: argument, input: input)) }
        }
    }

    private static func start(_ executable: URL, argument: String, input data: Data) -> Data? {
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
        try? input.fileHandleForWriting.write(contentsOf: data)
        try? input.fileHandleForWriting.close()
        let drawing = try? output.fileHandleForReading.readToEnd()
        watchdog.cancel()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? drawing : nil
    }
}

/// What the Quick Look extension asks its service for, because its sandbox doesn't allow it.
@objc public protocol PreviewServing {
    /// Takes an encoded `DiagramHelper.Request` and replies with an encoded `DiagramHelper.Drawing`, or nil.
    func draw(_ request: Data, reply: @escaping @Sendable (Data?) -> Void)
    /// Opens a web or mail link in its app, and a file in Letters.
    func open(_ url: URL)
}
