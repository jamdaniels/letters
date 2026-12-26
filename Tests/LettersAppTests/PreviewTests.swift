import Cocoa
import LettersCore
import Testing
@testable import Letters

@MainActor
struct PreviewTests {
    private func preview(_ text: String, _ name: String) -> (DocumentTextView?, EditorScrollView?) {
        _ = NSApplication.shared
        let controller = PreviewController()
        controller.loadView()
        controller.show(text, of: URL(filePath: "/tmp/\(name)"), settings: Settings())
        let scrollView = views(EditorScrollView.self, in: controller.view).first
        return (scrollView?.documentView as? DocumentTextView, scrollView)
    }

    @Test func startsAtTheTopAndCannotBeEdited() {
        for (name, text) in [("a.md", String(repeating: "A paragraph.\n\n", count: 300)), ("a.rs", String(repeating: "let a = 1;\n", count: 600))] {
            let (textView, scrollView) = preview(text, name)
            #expect(textView?.isEditable == false)
            #expect((textView?.frame.height ?? 0) > 5000)
            #expect(scrollView?.scrollOffset == 0)
        }
        #expect(preview("# Title", "a.md").0?.string == "Title")
        #expect(preview("", "a.md").0 == nil)
    }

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
