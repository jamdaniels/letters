import Cocoa
import LettersCore
import Testing
@testable import Letters

@MainActor
struct PreviewTests {
    @Test func leavesOutImagesThatNeedPermission() throws {
        let home = try #require(SessionStore.userHome)
        for folder in ["Desktop", "Documents/notes", "Downloads", "Library/Mobile Documents"] {
            #expect(!PreviewExtension.canRead(home.appending(path: folder).appending(path: "a.png")))
        }
        #expect(!PreviewExtension.canRead(URL(filePath: "/Volumes/Disk/a.png")))
        #expect(PreviewExtension.canRead(home.appending(path: "Code/a.png")))
        #expect(PreviewExtension.canRead(home.appending(path: "Documents2/a.png")))
    }
}
