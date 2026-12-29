import Cocoa
import Testing
@testable import Letters

/// Waits up to five seconds.
@discardableResult
@MainActor
func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
    for _ in 0..<500 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

@MainActor
func views<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
    guard let view else { return [] }
    return (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
}

/// An empty image.
func png(width: Int, height: Int) throws -> Data {
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    return try #require(bitmap.representation(using: .png, properties: [:]))
}
