import Cocoa
import ImageIO
import LettersCore

/// Images for Markdown as plain pixels, decoded in the helper process.
@MainActor
enum Pictures {
    /// All images of a text together, so that it can't fill the memory.
    nonisolated static let maxMemory = 1_000_000_000
    /// Larger files stay links.
    private nonisolated static let maxFileBytes = 200_000_000
    private static let maxProcesses = 4

    private static var processes = 0
    private static var waiting: [CheckedContinuation<Void, Never>] = []

    /// The longest side for each image when a text has this many: all of them fit in `maxMemory` together.
    static func maxPixels(count: Int) -> Int {
        [3000, 2000, 1500, 1000].first { $0 * $0 * 4 * count <= maxMemory }
            ?? max(1, Int((Double(maxMemory) / Double(4 * max(1, count))).squareRoot()))
    }

    /// In the helper, a few at a time. `anyFormat`: also formats that are rare on the web.
    static func decode(_ data: Data, maxPixels: Int, anyFormat: Bool) async -> NSImage? {
        if processes == maxProcesses { await withCheckedContinuation { waiting.append($0) } } else { processes += 1 }
        defer { if waiting.isEmpty { processes -= 1 } else { waiting.removeFirst().resume() } }
        guard !Task.isCancelled else { return nil }
        let picture = PreviewExtension.isRunning
            ? await PreviewService.drawPicture(data, maxPixels: maxPixels)
            : await DiagramHelper.drawPicture(data, maxPixels: maxPixels, anyFormat: anyFormat, with: DiagramStore.shared.executable)
        return picture.flatMap(image)
    }

    private static func image(_ picture: DiagramHelper.Picture) -> NSImage? {
        guard 1...100_000 ~= picture.width, 1...100_000 ~= picture.height, picture.bitmaps.count <= 2 else { return nil }
        let image = NSImage(size: NSSize(width: picture.width, height: picture.height))
        for bitmap in picture.bitmaps {
            let sizes = 1...DiagramHelper.maxPixels
            guard sizes ~= bitmap.width, sizes ~= bitmap.height, bitmap.pixels.count == bitmap.width * bitmap.height * 4,
                  let provider = CGDataProvider(data: bitmap.pixels as CFData), let space = CGColorSpace(name: CGColorSpace.displayP3),
                  let pixels = CGImage(
                      width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bitmap.width * 4, space: space,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                      decode: nil, shouldInterpolate: true, intent: .defaultIntent
                  ) else { return nil }
            let representation = NSBitmapImageRep(cgImage: pixels)
            representation.size = image.size
            image.addRepresentation(representation)
        }
        return image.representations.isEmpty ? nil : image
    }

    // MARK: - Files

    private static let files: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 200_000_000
        return cache
    }()

    private static func key(_ file: URL, _ maxPixels: Int) -> NSString? {
        DiskFileIO.currentVersion(of: file).map { "\(maxPixels) \($0.size) \($0.modificationDate.timeIntervalSinceReferenceDate) \(file.path)" as NSString }
    }

    /// Without reading the file; nil if it isn't known in its current version.
    static func known(_ file: URL, maxPixels: Int) -> NSImage? {
        key(file, maxPixels).flatMap(files.object)
    }

    /// The image in a file. Nil if it isn't one.
    static func load(_ file: URL, maxPixels: Int) async -> NSImage? {
        guard let key = key(file, maxPixels) else { return nil }
        if let image = files.object(forKey: key) { return image }
        guard let data = await Task.detached(priority: .userInitiated, operation: { DiskFileIO.readImage(at: file, maxBytes: maxFileBytes) }).value else { return nil }
        let isCameraFormat = await Task.detached { isCameraFormat(data) }.value
        let image = isCameraFormat ? await decodeCameraFormat(data, maxPixels: maxPixels) : await decode(data, maxPixels: maxPixels, anyFormat: true)
        if let image { files.setObject(image, forKey: key, cost: image.memory) }
        return image
    }

    /// macOS decodes HEIC and AVIF with a service that the helper's sandbox shuts out.
    nonisolated static func isCameraFormat(_ data: Data) -> Bool {
        // The type is in the first bytes: "ftyp", then the brand.
        guard data.count > 12, data.dropFirst(4).starts(with: Data("ftyp".utf8)) else { return false }
        guard ["heic", "heix", "heim", "heis", "hevc", "mif1", "msf1", "avif", "avis"].contains(String(decoding: data.dropFirst(8).prefix(4), as: UTF8.self)) else { return false }
        // Another format can have these bytes too, and belongs in the helper.
        let type = CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType) as String?
        return ["public.heic", "public.heics", "public.heif", "public.avif", "public.avis"].contains(type)
    }

    private struct Decoded: @unchecked Sendable { let image: NSImage }

    private static func decodeCameraFormat(_ data: Data, maxPixels: Int) async -> NSImage? {
        await Task.detached(priority: .userInitiated) { () -> Decoded? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil), let pixels = DiskFileIO.pixelCount(of: source), pixels <= 100_000_000 else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            guard let size = NSImage(data: data)?.size, size.width > 0, size.height > 0,
                  let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let isTurned = (size.width > size.height) != (bitmap.width > bitmap.height)
            return Decoded(image: NSImage(cgImage: bitmap, size: isTurned ? NSSize(width: size.height, height: size.width) : size))
        }.value?.image
    }
}

extension NSImage {
    /// Bytes its pixels take.
    var memory: Int { representations.reduce(0) { $0 + $1.pixelsWide * $1.pixelsHigh * 4 } }
}
