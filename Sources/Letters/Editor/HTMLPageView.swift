import Cocoa
import LettersCore
import WebKit

/// Shows an HTML or SVG file as a page, only to look at: scripts and the network are blocked, and the view never leaves
/// the page. It can use files from its own folder and, if it lies in there, from the folder in the sidebar.
///
/// Scripts stay off because they could get data out: when a script clicks a link, WebKit connects to its address before
/// it asks the app. Content rules, Lockdown Mode, a dead proxy and a sandboxed frame don't prevent that (macOS 27.3).
final class HTMLPageView: WKWebView, WKNavigationDelegate, Zoomable {
    var onOpenFile: ((URL) -> Void)?
    var onZoom: (() -> Void)?

    /// Height of the title bar, below which the page scrolls on.
    var topInset: CGFloat = 0 {
        didSet { if topInset != oldValue { obscuredContentInsets.top = topInset } }
    }

    private let files: PageFiles
    /// The last search, if the page doesn't have it.
    private(set) var missingQuery: String?
    /// Limits automatic reloads if WebKit keeps crashing on the same page.
    private var crashReloads = 0
    private var lastCrashTime: ContinuousClock.Instant?

    /// `openFolder`: the one in the sidebar, if any.
    init(openFolder: URL?) {
        files = PageFiles(openFolder: openFolder)
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(files, forURLScheme: PageFiles.scheme)
        super.init(frame: .zero, configuration: configuration)
        autoresizingMask = [.width, .height]
        allowsLinkPreview = false  // would load the link
        navigationDelegate = self
        unregisterDraggedTypes()  // dropped files open, like anywhere in the window
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Loads the page if its text or file changed. `reload` also picks up changes to the files it uses.
    func show(_ text: String, of file: URL, reload: Bool = false) {
        guard reload || files.text != text || files.page != file else { return }
        files.text = text
        files.page = file
        drawsBackground = !files.isSVG
        missingQuery = nil
        crashReloads = 0
        lastCrashTime = nil
        // The end of a page scrolls clear of the button. An SVG is centered in the whole window instead.
        obscuredContentInsets.bottom = files.isSVG ? 0 : GlassButton.clearance
        Task {
            // Without the rules nothing is loaded.
            guard let rules = await Self.networkBlocker.value else { return }
            configuration.userContentController.add(rules)
            // Reloading keeps the scroll position.
            if let url, isPage(url) { self.reload() } else { load(URLRequest(url: files.pageURL)) }
        }
    }

    /// An SVG lies on the window's own background, also below the title bar and when the theme changes. WebKit has no public
    /// setting for that; without this one, the SVG would be on white or dark gray.
    private var drawsBackground = true {
        didSet {
            guard drawsBackground != oldValue, responds(to: Selector(("_setDrawsBackground:"))) else { return }
            setValue(drawsBackground, forKey: "drawsBackground")
        }
    }

    /// Turning off JavaScript doesn't stop images, styles and fonts from the web.
    private static let networkBlocker = Task { @MainActor () -> WKContentRuleList? in
        let rules = """
        [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
         {"trigger": {"url-filter": "^\(PageFiles.scheme):"}, "action": {"type": "ignore-previous-rules"}},
         {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}}]
        """
        return try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "BlockNetwork", encodedContentRuleList: rules)
    }

    private func isPage(_ url: URL) -> Bool {
        PageFiles.file(for: url) == files.page.path
    }

    /// Selects the next match and scrolls to it.
    func find(_ query: String, forward: Bool, fromStart: Bool) async -> Bool {
        // The app's own scripts still run.
        if fromStart { _ = try? await evaluateJavaScript("getSelection().removeAllRanges()", in: nil, contentWorld: .defaultClient) }
        let options = WKFindConfiguration()
        options.backwards = !forward
        let isFound = (try? await find(query, configuration: options).matchFound) ?? false
        missingQuery = isFound ? nil : query
        return isFound
    }

    // MARK: - Zoomable

    /// Only an SVG can be zoomed in.
    var isSVG: Bool { files.isSVG }
    private(set) var zoom: CGFloat = 1
    var zoomRange: ClosedRange<CGFloat> { 1...10 }

    func setZoom(_ zoom: CGFloat, at point: NSPoint?) {
        self.zoom = clamped(zoom)
        onZoom?()
        applyZoom(at: point)
    }

    /// Resizes the image in its page, which scrolls when it gets too large. WebKit's own magnification would scale the
    /// empty space around the image too, jumps to a corner when set and ends pinching at three times the size.
    private func applyZoom(at point: NSPoint? = nil) {
        guard isSVG else { return }
        let point = point ?? NSPoint(x: bounds.midX, y: (bounds.height + topInset) / 2)
        let script = """
        const image = document.images[0], old = image?.getBoundingClientRect();
        if (!old?.width) return;
        const style = image.style, page = document.body.style;
        style.width = style.maxWidth = style.maxHeight = page.paddingBottom = '';
        if (zoom > 1) {
            const fit = image.getBoundingClientRect();
            style.maxWidth = style.maxHeight = 'none';
            style.width = fit.width * zoom + 'px';
            if (fit.height * zoom > innerHeight - 48) page.paddingBottom = clearance + 'px';
        }
        const now = image.getBoundingClientRect();
        scrollBy(now.left + (x - old.left) / old.width * now.width - x, now.top + (y - old.top) / old.height * now.height - y);
        \(Self.canMoveScript)
        """
        let arguments: [String: Any] = ["zoom": zoom, "x": point.x, "y": point.y - topInset, "clearance": GlassButton.clearance]
        updateCanMove(script, arguments: arguments)
    }

    // MARK: - Dragging

    /// Where the mouse was last while it drags the SVG, in the window.
    private var dragPoint: NSPoint?

    /// Whether a part of the SVG is out of view.
    private var canMove = false

    /// Shows an open hand where the SVG can be dragged, and returns whether it can.
    private static let canMoveScript = """
    const root = document.documentElement, canMove = root.scrollWidth > innerWidth || root.scrollHeight > innerHeight;
    root.style.cursor = canMove ? 'grab' : '';
    return canMove;
    """

    /// A larger window can show all of it.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard isSVG, zoom > 1 else { return }
        updateCanMove(Self.canMoveScript)
    }

    /// Runs a script that ends with `canMoveScript`. The app's own scripts still run.
    private func updateCanMove(_ script: String, arguments: [String: Any] = [:]) {
        callAsyncJavaScript(script, arguments: arguments, in: nil, in: .defaultClient) { [weak self] result in
            self?.canMove = (try? result.get()) as? Bool ?? false
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isSVG, canMove, convert(event.locationInWindow, from: nil).y >= topInset else { return super.mouseDown(with: event) }
        window?.makeFirstResponder(self)
        dragPoint = event.locationInWindow
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let last = dragPoint else { return super.mouseDragged(with: event) }
        let point = event.locationInWindow
        dragPoint = point
        callAsyncJavaScript("scrollBy(x, y)", arguments: ["x": last.x - point.x, "y": point.y - last.y], in: nil, in: .defaultClient)
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        guard dragPoint != nil else { return super.mouseUp(with: event) }
        dragPoint = nil
        let point = convert(event.locationInWindow, from: nil)
        let overSelf = bounds.contains(point) && point.y >= topInset && window?.contentView?.hitTest(event.locationInWindow)?.isDescendant(of: self) == true
        (overSelf && canMove ? NSCursor.openHand : .arrow).set()
    }

    override func magnify(with event: NSEvent) {
        guard isSVG else { return super.magnify(with: event) }
        pinch(with: event)
    }

    override func smartMagnify(with event: NSEvent) {
        guard isSVG else { return super.smartMagnify(with: event) }
        toggleZoom(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        if !isSVG || !zoomByScrolling(with: event) { super.scrollWheel(with: event) }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        missingQuery = nil  // from a search before the page was there
        // The page starts in its default size.
        if zoom > 1 { applyZoom() }
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences
    ) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.allowsContentJavaScript = false
        guard let url = action.request.url else { return (.cancel, preferences) }
        let file = PageFiles.file(for: url)
        if action.navigationType == .linkActivated {
            // Links within the page scroll.
            if isPage(url), action.targetFrame?.isMainFrame == true { return (.allow, preferences) }
            if let file { onOpenFile?(URL(fileURLWithPath: file)) } else { MarkdownLink.openExternal(url) }
            return (.cancel, preferences)
        }
        let isAllowed = action.targetFrame?.isMainFrame == false ? file != nil || ["about", "data"].contains(url.scheme) : isPage(url)
        return (isAllowed ? .allow : .cancel, preferences)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let now = ContinuousClock.now
        if let last = lastCrashTime, now - last > .seconds(10) { crashReloads = 0 }
        guard crashReloads < 2 else { return }
        crashReloads += 1
        lastCrashTime = now
        reload()
    }

    // MARK: - Context Menu

    /// Without the commands that leave the page or load from the web.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        menu.items.removeAll { item in
            guard let id = item.identifier?.rawValue else { return false }
            return ["OpenLink", "NewWindow", "Download"].contains(where: id.contains)
        }
    }
}

/// Serves the page's text, saved or not, and the files it can use. WebKit itself gets no access to files.
@MainActor
private final class PageFiles: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "letters-page"

    var page = URL(fileURLWithPath: "/")
    var text: String?
    private let openFolder: URL?
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(openFolder: URL?) {
        self.openFolder = openFolder
    }

    var isSVG: Bool { DocumentKind(fileName: page.lastPathComponent) == .svg }

    /// An SVG is shown as the image of a page around it, which centers it. Images can't run scripts or load anything.
    var pageURL: URL {
        let url = Self.url(for: page)
        return isSVG ? url.appending(queryItems: [URLQueryItem(name: "view", value: nil)]) : url
    }

    private var imagePage: String {
        let source = Self.url(for: page).absoluteString.replacing("&", with: "&amp;")
        // Centered and scaled like other images.
        return """
        <!DOCTYPE html><style>
        :root { color-scheme: light dark }
        body { margin: 0; box-sizing: border-box; min-width: max-content; min-height: 100vh; padding: 24px; display: grid; place-items: center }
        img { max-width: calc(100vw - 48px); max-height: calc(100vh - 48px) }
        </style><img src="\(source)">
        """
    }

    private static func url(for file: URL) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "file"
        components.path = file.path
        return components.url!
    }

    /// Path of the file a URL in the page stands for; nil for URLs elsewhere.
    static func file(for url: URL) -> String? {
        url.scheme == scheme && url.host() == "file" ? url.standardized.path(percentEncoded: false) : nil
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        running[id] = Task {
            let result = await response(to: task.request.url)
            guard !Task.isCancelled else { return }
            running[id] = nil
            guard let url = task.request.url, let (data, type) = result else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
            // The page's text is no longer in the file's encoding.
            task.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: "utf-8"))
            task.didReceive(data)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        running.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }

    private func response(to url: URL?) async -> (Data, String)? {
        guard let path = url.flatMap(Self.file(for:)) else { return nil }
        if path == page.path, let text {
            guard isSVG else { return (Data(text.utf8), "text/html") }
            return url?.query() == "view" ? (Data(imagePage.utf8), "text/html") : (Data(text.utf8), "image/svg+xml")
        }
        let folders = [page.deletingLastPathComponent()] + [openFolder].compactMap(\.self).filter { FileIdentity.contains($0, page) }
        return await Task.detached(priority: .userInitiated) {
            DiskFileIO.readPageResource(at: URL(fileURLWithPath: path), in: folders)
        }.value
    }
}
