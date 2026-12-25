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

    /// Opens a web or mail link. Other schemes could launch any app.
    @MainActor
    static func openExternal(_ url: URL) {
        if ["http", "https", "mailto"].contains(url.scheme?.lowercased()) { NSWorkspace.shared.open(url) } else { NSSound.beep() }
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
    /// How long to wait for new diagrams before their source is shown.
    private static let diagramDelay = Duration.milliseconds(400)

    /// Opens a linked file.
    var onOpenFile: ((URL) -> Void)?

    private var source: String?
    private var folder: URL?
    private var renderedFont: NSFont?
    private var blocks: [MarkdownBlock] = []
    private var anchors: [String: Int] = [:]
    private var parseTask: Task<Void, Never>?
    private var diagramTask: Task<Void, Never>?
    /// The text on screen isn't that of `source` yet.
    private var isPreparing = false
    /// Source line to scroll to once the text is there.
    private var pendingLine: Int?

    private var codeBlocks: [(block: CodeBlock, range: NSRange)] = []
    private let copyButton = CodeCopyButton()
    /// The code block under the mouse, which shows the copy button.
    private var hoveredCode: CodeBlock?
    private var scrollObserver: (any NSObjectProtocol)?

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
        copyButton.isHidden = true
        copyButton.onCopy = { [weak self] in self?.copyHoveredCode() ?? false }
        addSubview(copyButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Parses and styles the text; does nothing for what is already shown.
    func show(_ source: String, folder: URL?, font: NSFont) {
        if source == self.source, folder == self.folder {
            guard font != renderedFont else { return }
            renderedFont = font
            // Otherwise it is rendered with the new font soon.
            if !isPreparing { render(keepingPosition: true) }
            return
        }
        self.source = source
        self.folder = folder
        renderedFont = font
        parseTask?.cancel()
        parseTask = nil
        diagramTask?.cancel()
        isPreparing = true
        guard source.utf16.count > Self.liveParseLimit else {
            blocks = MarkdownDocument.parse(source)
            return renderWithDiagrams()
        }
        parseTask = Task { [weak self] in
            let blocks = await Task.detached(priority: .userInitiated) { MarkdownDocument.parse(source) }.value
            guard let self, !Task.isCancelled else { return }
            self.parseTask = nil
            self.blocks = blocks
            renderWithDiagrams()
        }
    }

    /// Renders once new diagrams are drawn. If that takes long, their source is shown until then.
    private func renderWithDiagrams() {
        let sources = blocks.filter(MarkdownRenderer.isDiagram).compactMap(\.spans.first?.text).filter { !DiagramStore.shared.isKnown($0) }
        guard !sources.isEmpty else { return render() }
        let interim = Task { [weak self] in
            try? await Task.sleep(for: Self.diagramDelay)
            if !Task.isCancelled { self?.render() }
        }
        diagramTask = Task { [weak self] in
            await withTaskCancellationHandler { await DiagramStore.shared.load(sources) } onCancel: { interim.cancel() }
            interim.cancel()
            if !Task.isCancelled { self?.render() }
        }
    }

    private func render(keepingPosition: Bool = false) {
        guard let font = renderedFont else { return }
        isPreparing = false
        let line = pendingLine ?? (keepingPosition ? firstVisibleLine : nil)
        pendingLine = nil
        let rendered = MarkdownRenderer(font: font, folder: folder, width: maxColumnWidth ?? max(frame.width, font.pointSize * 40)).render(blocks)
        anchors = rendered.anchors
        hideCopyButton()
        replaceContent(with: rendered.text.string) { storage, _ in storage.setAttributedString(rendered.text) }
        findCodeBlocks()
        layOutFullText()
        if let line { scroll(toLine: line) }
        onRendered?()
    }

    /// Called whenever the text was replaced, e.g. to search it again.
    var onRendered: (() -> Void)?

    /// AppKit draws a block's background only along with its text. A strip that shows just the space around the text,
    /// e.g. while scrolling, would stay empty, so the text nearby is always included.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect.insetBy(dx: 0, dy: -3 * (renderedFont?.pointSize ?? 0)))
    }

    // MARK: - Position in the source

    var firstVisibleLine: Int {
        guard let storage = textStorage, storage.length > 0 else { return 1 }
        let character = firstVisibleCharacter
        guard character > 0 else { return 1 }
        return storage.attribute(.sourceLine, at: min(character, storage.length - 1), effectiveRange: nil) as? Int ?? 1
    }

    func scroll(toLine line: Int) {
        guard !isPreparing else { pendingLine = line; return }
        guard let storage = textStorage, line > 1 else { return scrollToTop(character: 0) }
        var target = 0
        storage.enumerateAttribute(.sourceLine, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard let start = value as? Int, start <= line else { if value != nil { stop.pointee = true }; return }
            target = range.location
        }
        scrollToTop(character: target)
    }

    // MARK: - Copying code

    private func findCodeBlocks() {
        codeBlocks = []
        guard let storage = textStorage else { return }
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let block = (value as? NSParagraphStyle)?.textBlocks.last as? CodeBlock else { return }
            codeBlocks.append((block, range))
        }
    }

    override func mouseMoved(with event: NSEvent) {
        updateCopyButton(at: event.locationInWindow)
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        hideCopyButton()
        super.mouseExited(with: event)
    }

    override func isOverButton(_ location: NSPoint) -> Bool {
        !copyButton.isHidden && copyButton.frame.contains(convert(location, from: nil))
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        scrollObserver.map(NotificationCenter.default.removeObserver)
        scrollObserver = nil
        hideCopyButton()
        guard let clipView = superview as? NSClipView else { return }
        // Scrolling moves the text below the mouse. It hides the button or keeps it in sight, but never brings up another.
        scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clipView, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let hovered = self.hoveredCode, let window = self.window else { return }
                self.updateCopyButton(at: window.mouseLocationOutsideOfEventStream, only: hovered)
            }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize.width != frame.width { hideCopyButton() }
        super.setFrameSize(newSize)
    }

    private func updateCopyButton(at location: NSPoint, only block: CodeBlock? = nil) {
        guard let (code, rect) = code(at: convert(location, from: nil)), block == nil || code === block else { return hideCopyButton() }
        if code !== hoveredCode { copyButton.reset() }
        hoveredCode = code
        let size = CodeCopyButton.diameter
        let margin = min(6, (rect.height - size) / 2)
        // At the top right, or of a block that starts further up, as high as it can be seen.
        let y = min(max(rect.minY, uncoveredRect.minY) + margin, rect.maxY - margin - size)
        copyButton.setFrameOrigin(NSPoint(x: (rect.maxX - margin - size).rounded(), y: y.rounded()))
        copyButton.isHidden = false
    }

    private func hideCopyButton() {
        hoveredCode = nil
        copyButton.isHidden = true
        copyButton.reset()
    }

    /// The code block at a point, and its area.
    private func code(at point: NSPoint) -> (CodeBlock, NSRect)? {
        guard !codeBlocks.isEmpty, uncoveredRect.contains(point), let layoutManager, let textContainer else { return nil }
        let origin = textContainerOrigin
        let visible = layoutManager.characterRange(
            forGlyphRange: layoutManager.glyphRange(forBoundingRect: visibleRect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer),
            actualGlyphRange: nil
        )
        for (block, range) in codeBlocks where NSIntersectionRange(range, visible).length > 0 {
            let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
            let rect = block.contentRect(in: layoutManager.boundsRect(for: block, at: glyph, effectiveRange: nil)).offsetBy(dx: origin.x, dy: origin.y)
            if rect.contains(point) { return (block, rect) }
        }
        return nil
    }

    private func copyHoveredCode() -> Bool {
        guard let storage = textStorage, var range = codeBlocks.first(where: { $0.block === hoveredCode })?.range else { return false }
        if NSMaxRange(range) < storage.length { range.length -= 1 }  // the line break before the next block
        let code = (storage.string as NSString).substring(with: range)
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(code, forType: .string)
    }

    /// Formulas and diagrams are copied as their source.
    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        let range = selectedRange()
        guard [.string, .rtf].contains(type), let text = textStorage?.attributedSubstring(from: range) else {
            return super.writeSelection(to: pasteboard, type: type)
        }
        let result = NSMutableAttributedString(attributedString: text)
        var hasSource = false
        text.enumerateAttribute(.markdownSource, in: NSRange(location: 0, length: text.length), options: .reverse) { value, range, _ in
            guard let source = value as? String else { return }
            var attributes = text.attributes(at: range.location, effectiveRange: nil)
            attributes[.attachment] = nil
            result.replaceCharacters(in: range, with: NSAttributedString(string: source, attributes: attributes))
            hasSource = true
        }
        guard hasSource else { return super.writeSelection(to: pasteboard, type: type) }
        if type == .string { return pasteboard.setString(result.string, forType: type) }
        return pasteboard.setData(result.rtf(from: NSRange(location: 0, length: result.length)), forType: type)
    }

    // MARK: - Links

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else { return true }
        switch url.scheme?.lowercased() {
        case nil, "file":
            if let file = MarkdownLink.file(url, relativeTo: folder) {
                onOpenFile?(file)
            } else if let anchor = url.fragment(percentEncoded: false), let location = anchors[anchor.lowercased()] {
                scrollToTop(character: location)
            }
        default:
            MarkdownLink.openExternal(url)
        }
        return true
    }
}
