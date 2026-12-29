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

@MainActor
func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, in window: NSWindow, clicks: Int = 1) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(
        with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: clicks, pressure: 1
    ))
}

/// An empty image.
func png(width: Int, height: Int) throws -> Data {
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    return try #require(bitmap.representation(using: .png, properties: [:]))
}

/// An editor on screen, of 600 × 400. The window has to be kept.
@MainActor
func editor(_ text: String) -> (LettersTextView, EditorScrollView, NSWindow) {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: .borderless, backing: .buffered, defer: true)
    let scrollView = EditorScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    window.contentView = scrollView
    let view = LettersTextView()
    view.setPlainText(text, font: .systemFont(ofSize: 14))
    view.setFrameSize(scrollView.contentSize)
    scrollView.documentView = view
    view.setFrameOrigin(.zero)
    view.layOutFullText()
    return (view, scrollView, window)
}
