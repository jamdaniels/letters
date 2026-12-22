import Cocoa
import LettersCore

enum MarkdownLink {
    /// The file a link without scheme (or a file link) points to.
    static func file(_ url: URL, relativeTo folder: URL?) -> URL? {
        let path = url.path(percentEncoded: false)
        guard !path.isEmpty else { return nil }
        if url.isFileURL || path.hasPrefix("/") { return URL(fileURLWithPath: path).standardizedFileURL }
        return folder.map { $0.appending(path: path).standardizedFileURL }
    }

    /// Anchor of a heading as GitHub writes it.
    static func anchor(for heading: String) -> String {
        String(heading.lowercased().compactMap { character in
            if character.isLetter || character.isNumber || "-_".contains(character) { return character }
            return character == " " ? "-" : nil
        })
    }
}

/// Shows rendered Markdown, read-only.
final class MarkdownTextView: DocumentTextView, NSTextViewDelegate {
    /// Above this size (UTF-16 units) texts are parsed in the background.
    private static let liveParseLimit = 60_000

    /// Opens a linked file.
    var onOpenFile: ((URL) -> Void)?

    private var source: String?
    private var folder: URL?
    private var renderedFont: NSFont?
    private var blocks: [MarkdownBlock] = []
    private var anchors: [String: Int] = [:]
    private var parseTask: Task<Void, Never>?
    /// Source line to scroll to once the text is there.
    private var pendingLine: Int?

    override init() {
        super.init()
        isEditable = false
        isSelectable = true
        delegate = self
        linkTextAttributes = [
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: Palette.textMuted,
            .cursor: NSCursor.pointingHand,
        ]
        setAccessibilityLabel("Markdown")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Parses and styles the text; does nothing for what is already shown.
    func show(_ source: String, folder: URL?, font: NSFont) {
        if source == self.source, folder == self.folder {
            guard font != renderedFont else { return }
            renderedFont = font
            // Otherwise the running parse uses the new font.
            if parseTask == nil { render(keepingPosition: true) }
            return
        }
        self.source = source
        self.folder = folder
        renderedFont = font
        parseTask?.cancel()
        parseTask = nil
        guard source.utf16.count > Self.liveParseLimit else {
            blocks = MarkdownDocument.parse(source)
            return render()
        }
        parseTask = Task { [weak self] in
            let blocks = await Task.detached(priority: .userInitiated) { MarkdownDocument.parse(source) }.value
            guard let self, !Task.isCancelled else { return }
            self.parseTask = nil
            self.blocks = blocks
            render()
        }
    }

    private func render(keepingPosition: Bool = false) {
        guard let font = renderedFont else { return }
        let line = pendingLine ?? (keepingPosition ? firstVisibleLine : nil)
        pendingLine = nil
        let rendered = MarkdownRenderer(font: font, folder: folder, width: maxColumnWidth ?? max(frame.width, font.pointSize * 40)).render(blocks)
        anchors = rendered.anchors
        textStorage?.setAttributedString(rendered.text)
        if let line { scroll(toLine: line) }
        onRendered?()
    }

    /// Called whenever the text was replaced, e.g. to search it again.
    var onRendered: (() -> Void)?

    // MARK: - Position in the source

    var firstVisibleLine: Int {
        guard let storage = textStorage, storage.length > 0 else { return 1 }
        let character = firstVisibleCharacter
        guard character > 0 else { return 1 }
        return storage.attribute(.sourceLine, at: min(character, storage.length - 1), effectiveRange: nil) as? Int ?? 1
    }

    func scroll(toLine line: Int) {
        guard parseTask == nil else { pendingLine = line; return }
        guard let storage = textStorage, line > 1 else { return scrollToTop(character: 0) }
        var target = 0
        storage.enumerateAttribute(.sourceLine, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard let start = value as? Int, start <= line else { if value != nil { stop.pointee = true }; return }
            target = range.location
        }
        scrollToTop(character: target)
    }

    // MARK: - Links

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else { return true }
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto":
            NSWorkspace.shared.open(url)
        case nil, "file":
            if let file = MarkdownLink.file(url, relativeTo: folder) {
                onOpenFile?(file)
            } else if let anchor = url.fragment(percentEncoded: false), let location = anchors[anchor.lowercased()] {
                scrollToTop(character: location)
            }
        default:
            // Other schemes could launch any app.
            NSSound.beep()
        }
        return true
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " {
            if event.modifierFlags.contains(.shift) { scrollPageUp(nil) } else { scrollPageDown(nil) }
        } else {
            super.keyDown(with: event)
        }
    }
}
