import Cocoa
import LettersCore
import QuickLookUI

/// What Finder shows when Space is pressed on a file: Markdown as Letters shows it, and code in color. Runs in the Quick
/// Look extension inside the app, which is the same program again, started by the system in a sandbox.
@objc(PreviewController)
final class PreviewController: NSViewController, QLPreviewingController {
    /// Longer files are cut, so that the preview is there right away.
    private nonisolated static let maxBytes = 2_000_000

    private var pane: EditorPane?

    override func loadView() {
        view = PreviewView(frame: NSRect(x: 0, y: 0, width: 800, height: 700))
        preferredContentSize = view.frame.size
    }

    func preparePreviewOfFile(at url: URL) async throws {
        let text = try await Task.detached { try DiskFileIO.readPreview(at: url, maxBytes: Self.maxBytes) }.value
        show(text, of: url, settings: SessionStore.userSettings())
    }

    func show(_ text: String, of url: URL, settings: Settings) {
        view.subviews = []
        pane = nil
        guard !text.isEmpty else { return }
        let style = EditorStyle(font: FontResolver.resolve(settings: settings).font, contentWidth: settings.contentWidth, spellcheck: false)
        let pane = EditorPane(tab: TabRecord(content: text, filePath: url.path), style: style, openFolder: nil, mode: .view)
        guard let textView = pane.textView else { return }
        self.pane = pane
        // Files dropped on the preview are none of its business.
        textView.unregisterDraggedTypes()
        pane.onOpenLinkedFile = { PreviewService.open($0) }

        let scrollView = EditorScrollView(frame: view.bounds)
        scrollView.autoresizingMask = [.width, .height]
        view.addSubview(scrollView)
        textView.setFrameSize(scrollView.contentSize)
        scrollView.documentView = textView
        textView.setFrameOrigin(.zero)
        textView.layOutFullText()
        scrollView.scrollOffset = 0
    }
}

private final class PreviewView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Palette.bg.setFill()
        dirtyRect.fill()
    }
}
