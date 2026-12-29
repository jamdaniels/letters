import Cocoa
import LettersCore
import Testing
@testable import Letters

/// Files from strangers must not fill the memory or freeze the app.
@MainActor
@Suite(.serialized)
struct SafetyTests {
    private final class Marker {}
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private let view = MarkdownTextView()

    init() throws {
        _ = NSApplication.shared
        DiagramStore.shared.executable = Bundle(for: Marker.self).bundleURL.deletingLastPathComponent().appending(path: "LettersDiagrams")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        view.setFrameSize(NSSize(width: 600, height: 400))
    }

    private func write(_ data: Data, _ name: String) throws { try data.write(to: folder.appending(path: name)) }
    private func show(_ text: String) { view.show(text, folder: folder, font: .systemFont(ofSize: 15)) }
    private func imageSizes() -> [NSSize] {
        var sizes: [NSSize] = []
        view.textStorage?.enumerateAttribute(.attachment, in: view.textStorage!.fullRange) { value, _, _ in
            if let image = ((value as? NSTextAttachment)?.attachmentCell as? NSTextAttachmentCell)?.image { sizes.append(image.size) }
        }
        return sizes
    }

    /// Ten copies of ten copies, nine times over.
    private var endlessSVG: Data {
        let copies = (1...9).map { level in "<g id=\"a\(level)\">" + String(repeating: "<use xlink:href=\"#a\(level - 1)\"/>", count: 10) + "</g>" }.joined()
        return Data("""
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="90" height="20">\
        <defs><g id="a0"><rect width="5" height="5"/></g>\(copies)</defs><use xlink:href="#a9"/></svg>
        """.utf8)
    }

    @Test func imageFilesAreShownInTheirSize() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try write(png(width: 30, height: 20), "a b.png")
        try write(try #require(NSBitmapImageRep(data: png(width: 40, height: 10))?.tiffRepresentation), "c.tiff")
        try write(Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"50\" height=\"60\"/>".utf8), "d.svg")
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 70, height: 80))
        try write(page.dataWithPDF(inside: page.bounds), "e.pdf")
        show("![](a%20b.png) ![](c.tiff) <img src=\"d.svg\"> ![](e.pdf)")
        let sizes = [NSSize(width: 30, height: 20), NSSize(width: 40, height: 10), NSSize(width: 50, height: 60), NSSize(width: 70, height: 80)]
        #expect(await eventually { imageSizes() == sizes })

        // A changed file is read again with the next change of the text; an unchanged one is there right away.
        try write(png(width: 31, height: 21), "a b.png")
        show("Now ![](a%20b.png)")
        #expect(await eventually { imageSizes() == [NSSize(width: 31, height: 21)] })
        show("Then ![](a%20b.png)")
        #expect(imageSizes() == [NSSize(width: 31, height: 21)])
    }

    @Test func imageFilesThatFillTheMemoryStayLinks() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try write(endlessSVG, "endless.svg")
        try write(png(width: 20_000, height: 6000), "huge.png")
        #expect(mkfifo(folder.appending(path: "pipe.png").path, 0o600) == 0)
        try write(png(width: 30, height: 20), "good.png")
        show("![Endless](endless.svg) ![Huge](huge.png) ![Pipe](pipe.png) ![Device](/dev/zero) ![Good](good.png)")
        #expect(await eventually { view.string.hasPrefix("Endless Huge Pipe Device ") }, "the text doesn't wait for long")
        for _ in 0..<3 where imageSizes().isEmpty { await eventually { !imageSizes().isEmpty } }
        #expect(imageSizes() == [NSSize(width: 30, height: 20)])
    }

    /// Only these are decoded outside the helper.
    @Test func cameraFormatsAreRecognizedByMoreThanTheirFirstBytes() throws {
        let bitmap = try #require(NSBitmapImageRep(data: png(width: 64, height: 64)))
        let heic = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(heic, "public.heic" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(bitmap.cgImage), nil)
        #expect(CGImageDestinationFinalize(destination))
        #expect(Pictures.isCameraFormat(heic as Data))

        // A segment that is as long as "ft" says, and starts with the rest of the type.
        let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        let disguised = Data([0xFF, 0xD8, 0xFF, 0xE1]) + Data("ftypheic".utf8) + Data(count: 0x6674 - 8) + jpeg.dropFirst(2)
        #expect(NSBitmapImageRep(data: disguised)?.pixelsWide == 64)
        #expect(!Pictures.isCameraFormat(disguised))
    }

    @Test func theHelperEndsWhenItUsesTooMuchMemory() async {
        let start = ContinuousClock.now
        #expect(await DiagramHelper.drawPicture(endlessSVG, anyFormat: true, with: DiagramStore.shared.executable) == nil)
        #expect(ContinuousClock.now - start < .seconds(4), "before its time is over")
    }

    @Test func manyImagesFitInMemoryTogether() {
        #expect(Pictures.maxPixels(count: 1) == 3000 && Pictures.maxPixels(count: 27) == 3000)
        for count in [28, 60, 100, 250] {
            let pixels = Pictures.maxPixels(count: count)
            #expect(pixels * pixels * 4 * count <= Pictures.maxMemory)
        }
    }

    @Test func slowCodeAndHugeTablesDoNotFreeze() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = ContinuousClock()
        // Both took minutes. The time allowed is for debug builds on a busy Mac.
        #expect(clock.measure { _ = CodeHighlighter.colors(for: String(repeating: "a", count: 30_000), language: "c") } < .seconds(8))
        #expect(clock.measure { _ = CodeHighlighter.colors(for: String(repeating: "\n", count: 60_000), language: "javascript") } < .seconds(8))
        show("|" + String(repeating: "a|", count: 200) + "\n|" + String(repeating: "-|", count: 200) + "\n|" + String(repeating: "b|", count: 200) + "\n\nEnd")
        #expect(view.string.hasPrefix("a | a | ") && view.string.contains("b | b") && view.string.hasSuffix("End"))
    }

    @Test func codeWithoutTimeIsColoredLater() {
        let code = "let later = 1 // \(UUID())"
        #expect(CodeHighlighter.colors(for: code, language: "swift", until: .now).isEmpty)
        #expect(!CodeHighlighter.colors(for: code, language: "swift").isEmpty)
    }

    /// Images and diagrams from strangers are read in a process that can't do anything else.
    @Test func theHelperIsSandboxed() async throws {
        let helper = Process()
        let input = Pipe()
        helper.executableURL = DiagramStore.shared.executable
        helper.arguments = DiagramHelper.pictureArguments(maxPixels: 100, anyFormat: true)
        (helper.standardInput, helper.standardOutput) = (input, FileHandle.nullDevice)
        try helper.run()
        // It enters the sandbox, then waits for its input.
        defer { try? input.fileHandleForWriting.close() }
        typealias Check = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32) -> Int32
        let check = unsafeBitCast(try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_check")), to: Check.self)
        #expect(await eventually { check(helper.processIdentifier, nil, 0) == 1 })
        for operation in ["network-outbound", "file-read-data", "file-write-data", "process-exec*", "process-fork"] {
            #expect(check(helper.processIdentifier, operation, 0) == 1, "\(operation)")
        }
        #expect(check(getpid(), "network-outbound", 0) == 0, "the check itself works")
    }

    @Test func thePlaceIsKeptUntilTheTextIsThere() {
        defer { try? FileManager.default.removeItem(at: folder) }
        show(String(repeating: "A paragraph.\n\n", count: 6000))
        view.scroll(toLine: 500)
        #expect(view.firstVisibleLine == 500)
    }

    @Test func codeInPartsHasTheColorsOfTheWhole() {
        let line = "/* a\n b */ let name = \"text\" // comment 🎉\n"
        /// The color of each character. A comment that goes on in the next part is two ranges.
        func roles(_ text: String) -> [CodeHighlighter.Role?] {
            var roles = [CodeHighlighter.Role?](repeating: nil, count: text.utf16.count)
            for item in CodeHighlighter.colors(for: text, language: "swift") {
                for index in item.range.location..<NSMaxRange(item.range) { roles[index] = item.role }
            }
            return roles
        }
        let one = roles(line)
        #expect(Set(one) == [.comment, .keyword, .string, nil])
        #expect(roles(String(repeating: line, count: 200)) == Array(repeating: one, count: 200).flatMap(\.self))
    }
}
