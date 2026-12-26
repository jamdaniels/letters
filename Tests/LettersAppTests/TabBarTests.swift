import Cocoa
import Testing
@testable import Letters

/// A side of the tab strip fades only while there are more tabs to scroll to on it.
@MainActor
@Test func tabStripFadesOnlyWhereItScrolls() async throws {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
    let strip = TabBarView()
    window.contentView?.addSubview(strip)
    window.alphaValue = 0
    window.orderBack(nil)  // tabs open and close with an animation only in a visible window
    defer { window.orderOut(nil) }
    let scrollView = try #require(views(NSScrollView.self, in: strip).first)
    let fade = try #require(scrollView.layer?.mask as? CAGradientLayer)
    let ids = (0..<8).map { _ in UUID() }

    func fades() -> [Bool] {
        let colors = fade.colors as? [CGColor] ?? []
        return [colors.first, colors.last].map { $0??.alpha == 0 }
    }
    func show(_ count: Int) async throws {
        let tabs = ids.prefix(count).map { TabPresentation(id: $0, title: "Untitled", filePath: nil, isDirty: false, isPreview: false, canSave: false) }
        strip.reload(tabs: tabs, activeID: ids[count - 1])
        if count < 5 { #expect(fades() == [false, false]) }  // also while the strip still changes its width
        try await Task.sleep(for: .milliseconds(400))
        #expect(fade.frame.width == scrollView.bounds.width)
    }

    strip.availableWidth = 400
    for count in 1...4 {
        try await show(count)
        #expect(fades() == [false, false])
    }
    try await show(8)
    #expect(fades() == [true, false])
    scrollView.contentView.scroll(to: NSPoint(x: 50, y: 0))
    #expect(fades() == [true, true])
    scrollView.contentView.scroll(to: .zero)
    #expect(fades() == [false, true])
    try await show(2)
    #expect(fades() == [false, false])
}
