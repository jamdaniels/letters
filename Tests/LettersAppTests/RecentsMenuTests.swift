import Cocoa
import Testing
@testable import Letters

@MainActor
@Test func recentItemsOfTheSameNameShowTheirFolder() {
    let menu = NSMenu()
    let recents = RecentsMenu(target: AppDelegate())
    recents.fill(menu, with: ["/a/one/notes.md", "/a/two/notes.md", "/a/photo.png"].map(URL.init(fileURLWithPath:)))
    #expect(menu.items.map(\.title) == ["notes.md — one", "notes.md — two", "photo.png", "", "Clear Menu"])
    #expect(menu.items[2].representedObject as? URL == URL(fileURLWithPath: "/a/photo.png"))
    recents.fill(menu, with: [])
    #expect(menu.items.map(\.title) == ["Clear Menu"])
}
