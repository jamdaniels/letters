import Cocoa
import LettersCore
import Testing
@testable import Letters

/// Shows an image of this size in a view of 800 × 600 with a title bar of 50. The image can be 752 × 502.
@MainActor
private func makeView(width: Int, height: Int) throws -> ImageDocumentView {
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    // The window shows an image before it gives the view its size.
    let view = ImageDocumentView()
    view.show(TabRecord(filePath: file.path, isImage: true))
    view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    view.topInset = 50
    view.layoutSubtreeIfNeeded()
    return view
}

/// Where the image is in the view, from the top left.
@MainActor
private func imageFrame(in view: ImageDocumentView) throws -> NSRect {
    let image = try #require(view.documentView)
    return view.convert(image.bounds, from: image)
}

private func isClose(_ a: NSRect, _ b: NSRect) -> Bool {
    abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
}

@MainActor
@Test(arguments: [
    (64, 36, NSRect(x: 368, y: 307, width: 64, height: 36)),
    (3008, 1000, NSRect(x: 24, y: 200, width: 752, height: 250)),
    (500, 2008, NSRect(x: 337.5, y: 74, width: 125, height: 502)),
])
func imagesStartCenteredAndFit(width: Int, height: Int, expected: NSRect) throws {
    let view = try makeView(width: width, height: height)
    #expect(try isClose(imageFrame(in: view), expected))
    #expect(!view.canZoomOut)

    // Back in the default size, the image is where it was.
    view.setZoom(2, at: NSPoint(x: 200, y: 300))
    #expect(view.zoom == 2)
    view.resetZoom()
    #expect(try isClose(imageFrame(in: view), expected))
}

@MainActor
@Test func imagesFollowTheWindowOnlyInTheirDefaultSize() throws {
    let view = try makeView(width: 3008, height: 1000)
    view.setFrameSize(NSSize(width: 424, height: 600))
    view.layoutSubtreeIfNeeded()
    #expect(try isClose(imageFrame(in: view), NSRect(x: 24, y: 262.5, width: 376, height: 125)))

    view.setZoom(0.5, at: nil)
    view.setFrameSize(NSSize(width: 800, height: 600))
    view.layoutSubtreeIfNeeded()
    #expect(view.zoom == 0.5)

    // No smaller than the default size in the new window.
    view.setFrameSize(NSSize(width: 3000, height: 2000))
    view.layoutSubtreeIfNeeded()
    #expect(abs(view.zoom - 2952.0 / 3008) < 0.001)
}

@MainActor
@Test func zoomedImagesStayAtThePointAndScrollToTheirEdges() throws {
    let view = try makeView(width: 1504, height: 1004)
    let point = NSPoint(x: 300, y: 250)
    let image = try #require(view.documentView)
    let before = image.convert(point, from: view)
    view.setZoom(2, at: point)
    let after = image.convert(point, from: view)
    #expect(abs(before.x - after.x) < 1 && abs(before.y - after.y) < 1, "\(before) \(after)")

    // The end scrolls clear of the zoom control, the start of the title bar.
    view.contentView.scroll(to: view.contentView.constrainBoundsRect(NSRect(origin: NSPoint(x: 9999, y: -9999), size: view.contentView.bounds.size)).origin)
    #expect(try abs(imageFrame(in: view).maxX - 776) < 1)
    #expect(try abs(imageFrame(in: view).maxY - 544) < 1)
    view.contentView.scroll(to: view.contentView.constrainBoundsRect(NSRect(origin: NSPoint(x: -9999, y: 9999), size: view.contentView.bounds.size)).origin)
    #expect(try abs(imageFrame(in: view).minX - 24) < 1)
    #expect(try abs(imageFrame(in: view).minY - 74) < 1)
}

/// Pinching sends these. The fields aren't public, but the resulting event is a regular one.
@MainActor
private func pinch(_ view: NSView, by magnification: Double, phase: NSEvent.Phase) throws {
    let event = try #require(CGEvent(source: nil))
    event.type = try #require(CGEventType(rawValue: 29))
    event.setIntegerValueField(try #require(CGEventField(rawValue: 110)), value: 8)
    event.setDoubleValueField(try #require(CGEventField(rawValue: 113)), value: magnification)
    event.setIntegerValueField(try #require(CGEventField(rawValue: 132)), value: phase == .began ? 1 : phase == .changed ? 2 : 4)
    let pinch = try #require(NSEvent(cgEvent: event))
    try #require(pinch.type == .magnify)
    view.magnify(with: pinch)
}

@MainActor
@Test(arguments: [false, true])
func pinchingZoomsAndMovesTheSlider(isSVG: Bool) async throws {
    let view: any Zoomable
    if isSVG {
        let page = HTMLPageView(openFolder: nil)
        page.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        page.show(#"<svg xmlns="http://www.w3.org/2000/svg" width="30" height="20"/>"#, of: URL(fileURLWithPath: "/tmp/a.svg"))
        try await Task.sleep(for: .seconds(1))
        view = page
    } else {
        view = try makeView(width: 1504, height: 1004)
    }
    let window = NSWindow(contentRect: view.frame, styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.orderBack(nil)
    defer { window.close() }
    let control = ZoomControl()
    control.target = view
    let slider = try #require(control.contentView?.subviews.compactMap { $0 as? NSSlider }.first)
    #expect(slider.doubleValue == 0)

    let start = view.zoom
    // Over the control, it passes them on.
    try pinch(control, by: 0, phase: .began)
    try pinch(control, by: 0.5, phase: .changed)
    try pinch(control, by: 0.5, phase: .changed)
    try pinch(control, by: 0, phase: .ended)
    #expect(abs(view.zoom - start * 2.25) < 0.001, "\(start) \(view.zoom)")
    let expected = log(view.zoom / start) / log(view.zoomRange.upperBound / start)
    #expect(abs(slider.doubleValue - expected) < 0.01)

    // From exactly the width of the window, the image stays in view.
    if let view = view as? ImageDocumentView {
        view.setZoom(800.0 / 1504, at: nil)
        try pinch(view, by: 0.3, phase: .changed)
        #expect(try view.bounds.contains(NSPoint(x: imageFrame(in: view).midX, y: 300)))
    }

    // Never smaller than the default size.
    try pinch(view, by: 0, phase: .began)
    for _ in 0..<5 { try pinch(view, by: -0.5, phase: .changed) }
    try pinch(view, by: 0, phase: .ended)
    #expect(abs(view.zoom - start) < 0.001, "\(start) \(view.zoom)")
    #expect(slider.doubleValue < 0.001)
}

@MainActor
@Test(arguments: [false, true])
func scrollingWithCommandZooms(isSVG: Bool) throws {
    let view: any Zoomable
    if isSVG {
        let page = HTMLPageView(openFolder: nil)
        page.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        page.show("<svg/>", of: URL(fileURLWithPath: "/tmp/a.svg"))
        view = page
    } else {
        view = try makeView(width: 1504, height: 1004)
    }
    // At the screen's corner, where places on the screen and in the window are the same.
    let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.orderBack(nil)
    defer { window.close() }
    let screenHeight = try #require(NSScreen.screens.first).frame.height
    func scroll(_ lines: Int32, _ flags: CGEventFlags, unit: CGScrollEventUnit = .line) throws {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: unit, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0))
        event.flags = flags
        event.location = CGPoint(x: 400, y: screenHeight - 300)
        window.sendEvent(try #require(NSEvent(cgEvent: event)))
    }

    let start = view.zoom
    try scroll(1, [])
    #expect(view.zoom == start)
    try scroll(1, .maskCommand)
    #expect(abs(view.zoom - start * 1.1) < 0.001, "\(start) \(view.zoom)")
    try scroll(20, .maskCommand, unit: .pixel)
    #expect(abs(view.zoom - start * 1.21) < 0.001, "\(start) \(view.zoom)")
    // A fast turn doesn't jump, and it ends at the default size.
    try scroll(-50, .maskCommand)
    #expect(abs(view.zoom - start) < 0.001)
    try scroll(50, .maskCommand)
    #expect(abs(view.zoom - start * 1.331) < 0.001)
}

@MainActor
@Test func zoomedSVGsStayAtThePointAndScrollToTheirEdges() async throws {
    let page = HTMLPageView(openFolder: nil)
    page.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
    page.show(#"<svg xmlns="http://www.w3.org/2000/svg" width="100" height="80"/>"#, of: URL(fileURLWithPath: "/tmp/a.svg"))
    func frame() async throws -> String {
        try await page.evaluateJavaScript("""
        (() => { const r = document.images[0]?.getBoundingClientRect(); return r ? [r.x, r.y, r.width, r.height].map(Math.round).join() : '' })()
        """) as? String ?? ""
    }
    for _ in 0..<100 where try await frame() != "150,110,100,80" { try await Task.sleep(for: .milliseconds(100)) }
    #expect(try await frame() == "150,110,100,80")

    // The image's middle was at the point, and is still there.
    page.setZoom(2, at: nil)
    #expect(try await frame() == "100,70,200,160")
    page.setZoom(10, at: NSPoint(x: 200, y: 150))
    #expect(try await frame() == "-300,-250,1000,800")

    #expect(try await page.evaluateJavaScript("getComputedStyle(document.images[0]).cursor") as? String == "grab")

    // With 24 around, and clear of the buttons at the end.
    _ = try await page.evaluateJavaScript("scrollTo(9999, 9999)")
    #expect(try await frame() == "-624,-556,1000,800")
    _ = try await page.evaluateJavaScript("scrollTo(0, 0)")
    #expect(try await frame() == "24,24,1000,800")
    page.resetZoom()
    #expect(try await frame() == "150,110,100,80")
    #expect(try await page.evaluateJavaScript("getComputedStyle(document.images[0]).cursor") as? String == "auto")
}

@MainActor
private func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, in window: NSWindow) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(
        with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1
    ))
}

@MainActor
@Test func zoomedImagesFollowTheMouse() throws {
    let view = try makeView(width: 1504, height: 1004)
    let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let root = NSView(frame: view.frame)
    window.contentView = root
    root.addSubview(view)
    let control = ZoomControl()
    control.target = view
    root.addSubview(control)
    NSLayoutConstraint.activate([control.leadingAnchor.constraint(equalTo: root.leadingAnchor), control.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
    root.layoutSubtreeIfNeeded()
    window.orderBack(nil)
    defer { window.close() }
    func cursor(_ x: CGFloat, _ y: CGFloat) throws -> NSCursor {
        view.mouseMoved(with: try mouse(.mouseMoved, x, y, in: window))
        return NSCursor.current
    }

    // A hand only where there is something to move: not in the default size, over the control or in the title bar.
    NSCursor.iBeam.set()
    #expect(try cursor(400, 300) == .arrow)
    view.setZoom(1, at: nil)
    #expect(try cursor(400, 300) == .openHand)
    #expect(try cursor(50, 16) == .arrow)
    #expect(try cursor(400, 300) == .openHand)
    #expect(try cursor(400, 580) == .arrow)
    let start = try imageFrame(in: view)

    let target = try #require(view.hitTest(NSPoint(x: 400, y: 300)))
    target.mouseDown(with: try mouse(.leftMouseDown, 400, 300, in: window))
    #expect(NSCursor.current == .closedHand)
    target.mouseDragged(with: try mouse(.leftMouseDragged, 430, 280, in: window))
    #expect(try isClose(imageFrame(in: view), start.offsetBy(dx: 30, dy: 20)))
    // Not further than to its edges.
    target.mouseDragged(with: try mouse(.leftMouseDragged, 4000, 280, in: window))
    target.mouseUp(with: try mouse(.leftMouseUp, 400, 280, in: window))
    #expect(NSCursor.current == .openHand)
    #expect(try abs(imageFrame(in: view).minX - 24) < 1)
}
