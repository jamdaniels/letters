import Cocoa
import LettersCore

private extension NSToolbarItem.Identifier {
    static let sidebar = NSToolbarItem.Identifier("letters.sidebar")
    static let tabs = NSToolbarItem.Identifier("letters.tabs")
    static let newTab = NSToolbarItem.Identifier("letters.newTab")
}

private extension TabPresentation {
    init(_ tab: TabRecord) {
        self.init(id: tab.id, title: tab.title, filePath: tab.filePath, isDirty: tab.dirty, isPreview: tab.isPreview, canSave: !tab.isImage)
    }
}

/// What reaches beyond a single window.
@MainActor
protocol MainWindowHost: AnyObject {
    func openFolder(_ url: URL)
    /// Opens a file in the window of its folder, if that is open, or else in the frontmost one.
    func openFile(_ url: URL)
    /// Puts a file or folder at the top of File > Open Recent.
    func noteRecent(_ url: URL)
    /// Settings are shared by all windows.
    func settingsDidChange(_ settings: Settings, in controller: MainWindowController)
    /// Moves the notes of a closing window without a folder to the main window, and saves them there.
    /// Unless `mustSave`, the notes are taken over even if they can't be saved.
    func keepNotes(_ notes: [TabRecord], closed: ClosedTabHistory, mustSave: Bool) throws
    func windowDidClose(_ controller: MainWindowController)
    /// Files can be open in any window, so these reach all of them.
    func hasUnsavedChanges(in item: URL) -> Bool
    func rename(_ item: URL, to name: String) throws
    func moveToTrash(_ item: URL) throws
    var isQuitting: Bool { get }
}

/// Coordinates a window: sidebar, tab strip, editors, Find and settings. Documents and session
/// persistence are handled by `DocumentController` and `SessionAutosaver`. The main window keeps notes and loose
/// files; every opened folder has a window of its own, and there can be further windows without a folder.
final class MainWindowController: NSWindowController,
                                  NSWindowDelegate,
                                  NSToolbarDelegate,
                                  NSMenuItemValidation,
                                  TabBarViewDelegate,
                                  FindBarViewDelegate,
                                  QuickOpenViewDelegate,
                                  SettingsPopoverDelegate,
                                  SidebarDelegate,
                                  DocumentControllerDelegate {
    private static let frameAutosaveName = "LettersMainWindow"

    weak var host: MainWindowHost?
    /// The folder in the sidebar, if any.
    let folderURL: URL?
    /// The main window only hides when closed. The others go away for good.
    private let isMain: Bool

    private let loadResult: SessionLoadResult
    private let sessionURL: URL
    private let tabManager: TabManager
    private let documents: DocumentController
    private lazy var autosaver = makeAutosaver()
    private(set) var settings: Settings
    private var editorFont: NSFont
    private var windowState: WindowState
    /// Set while the window closes although its session can't be saved.
    private var closesUnsaved = false

    private let rootView = RootCanvasView()
    /// Liquid Glass behind the sidebar over the window's full height, if turned on.
    private let sidebarGlass = NSGlassEffectView()
    private let splitViewController = SidebarSplitViewController()
    private let sidebar: SidebarViewController
    private let sidebarItem: NSSplitViewItem
    /// The Find bar, if shown, above the text. Without it the text goes on below the title bar.
    private let contentView = NSStackView()
    private lazy var contentLeading = contentView.leadingAnchor.constraint(equalTo: splitViewController.splitViewItems[1].viewController.view.leadingAnchor)
    private lazy var contentTop = contentView.topAnchor.constraint(equalTo: rootView.topAnchor)
    private let titleBarBackground = TitleBarBackground()
    private let titleBarMouseArea = TitleBarMouseArea()
    private var titleBarHeight: CGFloat = 0
    private let tabBarView = TabBarView()
    /// The strip with a space before it, which moves the centered strip to the middle of the text beside the sidebar.
    private let tabStripContainer = NSView()
    private lazy var tabStripLeading = tabBarView.leadingAnchor.constraint(equalTo: tabStripContainer.leadingAnchor)
    private let findBarView = FindBarView()
    private let editorScrollView = EditorScrollView()
    private static let modeButtonWidth: CGFloat = 44
    /// Switches between View and Edit.
    private lazy var modeButton = GlassButton(symbolName: "eye", tooltip: "View (⌘E)", width: Self.modeButtonWidth, target: self, action: #selector(toggleReading(_:)))
    private let zoomControl = ZoomControl()
    /// Beside the mode button, if that is shown.
    private lazy var zoomTrailing = zoomControl.trailingAnchor.constraint(equalTo: rootView.trailingAnchor)
    private let noticeView = NoticeView()
    /// Above the zoom control, if that is shown: a small window has no room beside it.
    private lazy var noticeBottom = noticeView.bottomAnchor.constraint(equalTo: modeButton.bottomAnchor)
    private let quickOpenView: QuickOpenView
    /// Files shown in this window, the last one first.
    private var shownFiles: [URL] = []
    private weak var sidebarToggle: NSView?
    private let settingsPopover: SettingsPopoverController

    private var currentFindResult: FindResult = .empty
    private var isFindVisible: Bool { !findBarView.isHidden }

    /// One `EditorPane` per tab (created lazily on first display) preserves undo history,
    /// caret, selection, and scroll offset across tab switches.
    private var editorPanes: [UUID: EditorPane] = [:]
    private var mountedPaneID: UUID?
    private let imageView = ImageDocumentView()

    /// `sharedSettings`: those of the other windows, which take precedence over the session's.
    init(session loaded: SessionLoadResult, sessionURL: URL, folder: URL? = nil, isMain: Bool = true, sharedSettings: Settings? = nil) {
        let settings = sharedSettings ?? loaded.session.settings
        var loadResult = loaded
        loadResult.session = SessionData()  // the tabs have its texts, which would stay in memory
        self.loadResult = loadResult
        self.sessionURL = sessionURL
        self.folderURL = folder
        self.isMain = isMain
        self.settings = settings
        self.windowState = loaded.session.window
        self.windowState.folder = folder?.path
        if let folder, self.windowState.folderBookmark == nil {
            self.windowState.folderBookmark = try? folder.bookmarkData()
        }
        self.editorFont = FontResolver.resolve(settings: settings).font
        self.sidebar = SidebarViewController(folder: folder)
        self.quickOpenView = QuickOpenView(folder: folder)
        self.sidebarItem = NSSplitViewItem(viewController: sidebar)
        self.tabManager = TabManager(tabs: loaded.session.toTabRecords(), activeIndex: loaded.session.activeTab)
        self.documents = DocumentController(tabs: tabManager, closedTabs: loaded.session.recentlyClosed)
        self.settingsPopover = SettingsPopoverController(settings: settings)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: LettersDefaults.defaultWindowWidth, height: LettersDefaults.defaultWindowHeight),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.minSize = NSSize(width: LettersDefaults.minWindowWidth, height: LettersDefaults.minWindowHeight)
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true  // the title bar has its own background
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false

        super.init(window: window)
        window.delegate = self
        settingsPopover.delegate = self
        documents.delegate = self
        sidebar.delegate = self

        setupToolbar()
        setupLayout()
        restoreWindowFrame()
        updateTabStripWidth()
        applyTheme()
        applyGlassSidebar()
        syncAllUI(focusEditor: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Reports session restore problems and refreshes restored documents from disk.
    func didFinishLaunching() {
        presentSessionLoadProblem()
        documents.startWatching()
    }

    // MARK: - Setup

    private func setupToolbar() {
        guard let window else { return }
        tabStripContainer.translatesAutoresizingMaskIntoConstraints = false
        tabStripContainer.addSubview(tabBarView)
        NSLayoutConstraint.activate([
            tabStripLeading,
            tabBarView.trailingAnchor.constraint(equalTo: tabStripContainer.trailingAnchor),
            tabBarView.topAnchor.constraint(equalTo: tabStripContainer.topAnchor),
            tabBarView.bottomAnchor.constraint(equalTo: tabStripContainer.bottomAnchor),
        ])
        tabBarView.onWidthChange = { [weak self] width, isAnimated in self?.centerTabStrip(width: width, isAnimated: isAnimated) }

        let toolbar = NSToolbar(identifier: "LettersToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [.tabs, .newTab]
        window.toolbarStyle = .unified
        window.toolbar = toolbar
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebar, .flexibleSpace, .tabs, .newTab, .flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case .sidebar:
            let button = FlatButton(
                symbolName: "sidebar.left", pointSize: 12, tooltip: "Sidebar (⌘B)", diameter: TabBarView.height, target: self, action: #selector(toggleFileSidebar(_:))
            )
            button.style = .plain
            sidebarToggle = button
            return makeButtonItem(itemIdentifier, label: "Sidebar", button: button, leading: 2)
        case .tabs:
            return makeItem(itemIdentifier, label: "Tabs", view: tabStripContainer)
        case .newTab:
            let button = GlassButton(symbolName: "plus", tooltip: "New Tab (⌘T)", target: self, action: #selector(newTab(_:)))
            return makeButtonItem(itemIdentifier, label: "New Tab", button: button, leading: Self.newTabGap)
        default:
            return nil
        }
    }

    private func makeButtonItem(_ identifier: NSToolbarItem.Identifier, label: String, button: NSButton, leading: CGFloat) -> NSToolbarItem {
        // A plain container: an NSButton hosted directly gets the system glass platter.
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(button)
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: container.topAnchor),
            button.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            button.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: leading),
            button.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        return makeItem(identifier, label: label, view: container)
    }

    private func makeItem(_ identifier: NSToolbarItem.Identifier, label: String, view: NSView) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.view = view
        item.isBordered = false
        item.visibilityPriority = .high
        return item
    }

    private func setupLayout() {
        guard let window else { return }
        rootView.onFileURLsDropped = { [weak self] urls in self?.openFiles(urls: urls) }
        rootView.onCancel = { [weak self] in self?.hideFindBar() }
        rootView.onLayout = { [weak self] height in
            guard let self, height != titleBarHeight else { return }
            titleBarHeight = height
            layOutContentTop()
        }
        rootView.onTitleBarHover = { [weak self] isHovered in self?.titleBarBackground.isShown = isHovered }
        window.contentView = rootView

        tabBarView.delegate = self
        editorScrollView.translatesAutoresizingMaskIntoConstraints = false
        titleBarMouseArea.onScroll = { [weak self] event in self?.activeView.scrollWheel(with: event) }
        modeButton.onScroll = { [weak self] event in self?.activeView.scrollWheel(with: event) }

        findBarView.delegate = self
        findBarView.isHidden = true
        contentView.orientation = .vertical
        contentView.spacing = 0
        contentView.clipsToBounds = true  // the Find bar slides in from below the title bar
        for view in [findBarView, editorScrollView] {
            contentView.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: contentView.widthAnchor).isActive = true
        }
        setupSplitView()
    }

    private func setupSplitView() {
        let splitView = splitViewController.splitView
        sidebarItem.minimumThickness = LettersDefaults.minSidebarWidth
        sidebarItem.maximumThickness = LettersDefaults.maxSidebarWidth
        sidebarItem.holdingPriority = .defaultLow + 1  // resizing the window resizes the text
        sidebarItem.canCollapse = false  // only by the button, not by dragging
        splitViewController.addSplitViewItem(sidebarItem)

        let content = NSViewController()
        content.view = NSView()
        contentView.translatesAutoresizingMaskIntoConstraints = false
        // Right after the line beside the sidebar, which would change its color on it. The text starts a little later.
        let titleBarLeading = titleBarBackground.leadingAnchor.constraint(equalTo: rootView.leadingAnchor)
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 300
        splitViewController.addSplitViewItem(contentItem)

        // The split lies below the title bar, which spans the whole window. Panes that reach under it would each get their
        // own piece of it from AppKit. So the content, which does, only follows its pane instead of being in it.
        let view = splitViewController.view
        view.translatesAutoresizingMaskIntoConstraints = false
        sidebarGlass.cornerRadius = 0
        // Not `tintColor`: the system drops that while the window is inactive.
        sidebarGlass.contentView = NSBox(fill: Palette.glassTint)
        sidebarGlass.autoresizingMask = .height
        rootView.addSubview(sidebarGlass)
        rootView.addSubview(view)
        rootView.addSubview(contentView)
        rootView.addSubview(titleBarBackground)
        rootView.addSubview(titleBarMouseArea)
        rootView.addSubview(splitViewController.dividerView)
        rootView.addSubview(modeButton)
        rootView.addSubview(zoomControl)
        rootView.addSubview(noticeView)
        quickOpenView.delegate = self
        rootView.addSubview(quickOpenView)
        splitViewController.onSidebarWidthChange = { [weak self] in
            guard let self else { return }
            layOutContentLeading()
            titleBarLeading.constant = splitViewController.edgeX > 0 ? splitViewController.edgeX + 1 : 0
            placeSidebarGlass()
            updateTabStripWidth()
        }
        NSLayoutConstraint.activate([
            contentLeading,
            contentView.trailingAnchor.constraint(equalTo: content.view.trailingAnchor),
            contentTop,
            contentView.bottomAnchor.constraint(equalTo: content.view.bottomAnchor),

            titleBarBackground.topAnchor.constraint(equalTo: rootView.topAnchor),
            titleBarLeading,
            titleBarBackground.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            titleBarBackground.bottomAnchor.constraint(equalTo: rootView.safeAreaLayoutGuide.topAnchor),
            titleBarMouseArea.topAnchor.constraint(equalTo: rootView.topAnchor),
            titleBarMouseArea.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            titleBarMouseArea.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            titleBarMouseArea.bottomAnchor.constraint(equalTo: rootView.safeAreaLayoutGuide.topAnchor),

            view.topAnchor.constraint(equalTo: rootView.safeAreaLayoutGuide.topAnchor),
            view.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),

            modeButton.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -GlassButton.margin),
            modeButton.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -GlassButton.margin),
            zoomTrailing,
            zoomControl.bottomAnchor.constraint(equalTo: modeButton.bottomAnchor),
            noticeView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            noticeBottom,

            quickOpenView.topAnchor.constraint(equalTo: rootView.topAnchor),
            quickOpenView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            quickOpenView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            quickOpenView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
        ])
        rootView.layoutSubtreeIfNeeded()
        splitView.setPosition(LettersDefaults.sidebarWidth, ofDividerAt: 0)
        splitView.autosaveName = "LettersSidebar"
        sidebarItem.isCollapsed = !windowState.isSidebarVisible
    }

    /// Images and pages go on to the line beside the sidebar. Text starts a little later.
    private func layOutContentLeading() {
        contentLeading.constant = showsText ? splitViewController.contentInset : splitViewController.edgeInset
    }

    /// Lets the content go on below the title bar, unless the Find bar is between them. The text stays where it is
    /// scrolled to.
    private func layOutContentTop() {
        let offset = editorScrollView.scrollOffset
        let covered = isFindVisible ? 0 : titleBarHeight
        contentTop.constant = isFindVisible ? titleBarHeight : 0
        editorScrollView.titleBarHeight = covered
        // Images and pages are as large as the scroll view and keep clear of the title bar by themselves.
        editorScrollView.contentInsets.top = showsText ? covered : 0
        imageView.topInset = covered
        activeEditorPane?.page?.topInset = covered
        contentView.layoutSubtreeIfNeeded()
        editorScrollView.scrollOffset = offset
    }

    /// AppKit autosaves the frame; the first launch centers the window.
    private func restoreWindowFrame() {
        guard let window else { return }
        guard isMain else {
            // The other windows keep their frame in their session.
            if let frame = windowState.frame {
                window.setFrame(from: frame)
            } else {
                if folderURL != nil {
                    window.setContentSize(NSSize(width: LettersDefaults.defaultWindowWidth + LettersDefaults.sidebarWidth, height: 720))
                }
                window.center()
            }
            return
        }
        if !window.setFrameUsingName(Self.frameAutosaveName) {
            window.center()
        }
        window.setFrameAutosaveName(Self.frameAutosaveName)
    }

    private func makeAutosaver() -> SessionAutosaver {
        let autosaver = SessionAutosaver(url: sessionURL, isEnabled: loadResult.isSafeToSave) { [unowned self] in
            currentSession()
        }
        autosaver.onFailure = { [weak self] error in self?.presentSessionSaveFailure(error) }
        return autosaver
    }

    // MARK: - Editor Panes

    @discardableResult
    private func ensureEditorPane(for tab: TabRecord) -> EditorPane {
        if let existing = editorPanes[tab.id] { return existing }
        let pane = EditorPane(tab: tab, style: editorStyle, openFolder: folderURL, mode: settings.openMode)
        let tabID = tab.id
        pane.onTextChanged = { [weak self] in self?.editorTextDidChange(tabID: tabID) }
        pane.onFileURLsDropped = { [weak self] urls in self?.openFiles(urls: urls) }
        pane.onOpenLinkedFile = { [weak self] url in self?.openFiles(urls: [url]) }
        pane.onRendered = { [weak self] in
            guard let self, isFindVisible, tabID == tabManager.activeTabID else { return }
            rerunFind(preserveActiveIndex: true, selectAndScroll: false)
        }
        editorPanes[tab.id] = pane
        return pane
    }

    private var editorStyle: EditorStyle {
        EditorStyle(font: editorFont, contentWidth: settings.contentWidth, spellcheck: settings.spellcheck)
    }

    /// Nil if the active tab shows an image.
    private var activeEditorPane: EditorPane? {
        tabManager.activeTab.isImage ? nil : ensureEditorPane(for: tabManager.activeTab)
    }

    /// Nil if the active tab shows an image or an HTML page.
    private var activeTextView: DocumentTextView? { activeEditorPane?.textView }

    /// Whether the active tab shows text, not an image or a page.
    private var showsText: Bool { !tabManager.activeTab.isImage && activeEditorPane?.page == nil }

    /// What the active tab shows.
    private var activeView: NSView { activeTextView ?? activeEditorPane?.page ?? imageView }

    /// The image on screen, if any.
    private var zoomable: (any Zoomable)? {
        guard let pane = activeEditorPane else { return imageView.hasImage ? imageView : nil }
        return pane.page.flatMap { $0.isSVG ? $0 : nil }
    }

    private func discardPane(id: UUID) {
        editorPanes.removeValue(forKey: id)
        if mountedPaneID == id { mountedPaneID = nil }
    }

    /// Mounts what the active tab shows (focusing it when that changed). Typography changes reach
    /// editors lazily, when they are shown.
    private func mountActiveView(focus: Bool) {
        let active = tabManager.activeTab
        let pane = activeEditorPane
        if let pane {
            pane.update(tab: active, style: editorStyle)
            imageView.clear()
        } else {
            imageView.show(active)
        }
        let view = activeView
        let textView = pane?.textView

        let isNew = mountedPaneID != active.id || editorScrollView.documentView !== view
        if isNew {
            leaveMountedPane(for: active.id)
            layOutContentLeading()
            layOutContentTop()
            if let textView {
                // The text view may have missed window resizes while it was not shown.
                textView.setFrameSize(NSSize(width: editorScrollView.contentSize.width, height: textView.frame.height))
                textView.layoutManager?.ensureLayout(
                    forBoundingRect: NSRect(x: 0, y: 0, width: textView.frame.width, height: textView.savedScrollOffset + editorScrollView.contentSize.height),
                    in: textView.textContainer!
                )
                editorScrollView.documentView = textView
                editorScrollView.scrollOffset = textView.savedScrollOffset
            } else {
                // An image or a page is as large as the scroll view.
                view.setFrameSize(editorScrollView.contentSize)
                editorScrollView.documentView = view
            }
            mountedPaneID = active.id
            noticeView.hide()
        }
        textView?.layOutFullText()
        // The text can have become shorter in the background.
        if isNew, textView != nil { editorScrollView.scrollIntoBounds() }
        if focus || isNew { window?.makeFirstResponder(view) }
    }

    private func leaveMountedPane(for id: UUID) {
        guard let oldID = mountedPaneID, oldID != id, let textView = editorPanes[oldID]?.textView else { return }
        textView.clearFindHighlights()
        textView.savedScrollOffset = editorScrollView.scrollOffset
    }

    // MARK: - UI Synchronization

    /// Common follow-up after the tab list or the active tab changed.
    private func tabsDidChange(focusEditor: Bool = false) {
        syncAllUI(focusEditor: focusEditor)
        autosaver.schedule()
        documents.tabsDidChange()
    }

    private func syncAllUI(focusEditor: Bool) {
        tabBarView.reload(tabs: tabManager.tabs.map(TabPresentation.init), activeID: tabManager.activeTabID)
        mountActiveView(focus: focusEditor)
        syncWindowDocumentState()
        syncModeButton()
        syncZoomControl()
        sidebar.setActiveFile(tabManager.activeTab.fileURL)
        noteShownFile()
        if isFindVisible {
            rerunFind(preserveActiveIndex: false, selectAndScroll: false)
        }
    }

    private func noteShownFile() {
        guard let url = tabManager.activeTab.fileURL, url != shownFiles.first else { return }
        shownFiles.removeAll { $0 == url }
        shownFiles.insert(url, at: 0)
        if shownFiles.count > 50 { shownFiles.removeLast() }
    }

    private func syncWindowDocumentState() {
        guard let window else { return }
        let active = tabManager.activeTab
        let title = folderURL.map { "\(active.title) — \($0.lastPathComponent)" } ?? active.title
        if window.title != title { window.title = title }
        if window.representedURL != active.fileURL { window.representedURL = active.fileURL }
        if window.isDocumentEdited != active.dirty { window.isDocumentEdited = active.dirty }
    }

    /// Images and notes have only one mode, so no button.
    private func syncModeButton(isAnimated: Bool = false) {
        let pane = activeEditorPane
        modeButton.isHidden = pane?.canRead != true
        if pane?.isReading == true {
            modeButton.setSymbol("square.and.pencil", tooltip: "Edit (⌘E)", isAnimated: isAnimated)
        } else {
            modeButton.setSymbol("eye", tooltip: "View (⌘E)", isAnimated: isAnimated)
        }
    }

    private func syncZoomControl() {
        zoomControl.target = zoomable
        zoomTrailing.constant = -GlassButton.margin - (modeButton.isHidden ? 0 : Self.modeButtonWidth + 8)
        noticeBottom.constant = zoomControl.isHidden ? 0 : -GlassButton.height - 8
    }

    private func editorTextDidChange(tabID: UUID) {
        guard let pane = editorPanes[tabID], let old = tabManager.tab(id: tabID) else { return }
        tabManager.updateContent(id: tabID, content: pane.text)
        guard let tab = tabManager.tab(id: tabID) else { return }

        if tab.dirty != old.dirty || tab.title != old.title || tab.isPreview != old.isPreview {
            tabBarView.update(tab: TabPresentation(tab))
        }
        if old.isPreview, !tab.isPreview, let url = tab.fileURL { documentWasOpened(url) }
        if tabID == tabManager.activeTabID {
            syncWindowDocumentState()
            if isFindVisible {
                rerunFind(preserveActiveIndex: true, selectAndScroll: false)
            }
        }
        autosaver.schedule()
    }

    // MARK: - DocumentControllerDelegate

    func documentWasOpened(_ url: URL) { host?.noteRecent(url) }

    func documentsDidChange(replaced: Set<UUID>, removed: Set<UUID>) {
        removed.forEach(discardPane(id:))
        for id in replaced {
            if let pane = editorPanes[id], let tab = tabManager.tab(id: id) {
                pane.replaceText(tab.content)
            }
        }
        tabsDidChange()
    }

    // MARK: - Actions (reached through the responder chain)

    @objc func newTab(_ sender: Any?) {
        tabManager.addNewTab()
        tabsDidChange(focusEditor: true)
    }

    @objc func openDocument(_ sender: Any?) {
        Task { openFiles(urls: await documents.runOpenPanel()) }
    }

    /// Files open here; folders get their own window.
    func openFiles(urls: [URL]) {
        let urls = urls.map(\.followingFolderLink)
        let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        let files = urls.filter { !folders.contains($0) }
        folders.forEach { host?.openFolder($0) }
        guard !files.isEmpty else { return }
        Task { await documents.open(files) }
    }

    /// Not `toggleSidebar`: the split view controller has its own, which would get the menu item first.
    @objc func toggleFileSidebar(_ sender: Any?) {
        settingsPopover.close()  // its button moves away
        windowState.isSidebarVisible.toggle()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.25
            context.timingFunction = TabBarView.slide
            sidebarItem.animator().isCollapsed = !windowState.isSidebarVisible
        }
        autosaver.schedule()
    }

    /// Switches a file between View and Edit, staying at the same place in the text.
    @objc func toggleReading(_ sender: Any?) {
        guard let pane = activeEditorPane, pane.canRead else { return }
        guard pane.isMarkdown else {
            // A page and its source each keep their own place.
            pane.textView?.savedScrollOffset = editorScrollView.scrollOffset
            pane.toggleReading()
            syncModeButton(isAnimated: true)
            return syncAllUI(focusEditor: true)
        }
        let line = pane.firstVisibleLine
        pane.toggleReading()
        syncModeButton(isAnimated: true)
        syncAllUI(focusEditor: true)
        pane.scroll(toLine: line)
    }

    // MARK: - SidebarDelegate

    func sidebarDidOpenFile(_ url: URL, preview: Bool) {
        Task { await documents.open([url], preview: preview) }
    }

    func sidebarDidRequestOpenFolder() {
        Task { openFiles(urls: await documents.runOpenPanel(foldersOnly: true)) }
    }

    func sidebarDidRequestSettings() { toggleSettings() }

    /// Asks again, with the reason, until the name works or the user cancels.
    func sidebarDidRequestRename(_ url: URL, isDirectory: Bool) {
        Task {
            var name = url.lastPathComponent
            var problem: String?
            while let newName = await RenameAlert(item: url, isDirectory: isDirectory, name: name, problem: problem).present(for: window) {
                do {
                    try host?.rename(url, to: newName)
                    return
                } catch {
                    (name, problem) = (newName, error.localizedDescription)
                }
            }
        }
    }

    func sidebarDidRequestMoveToTrash(_ url: URL) {
        Task {
            let hasUnsavedChanges = host?.hasUnsavedChanges(in: url) == true
            let alert = NSAlert(
                "Move “\(url.lastPathComponent)” to the Trash?", hasUnsavedChanges ? "Unsaved changes stay open in their tabs." : "",
                buttons: ["Move to Trash", "Cancel"]
            )
            alert.buttons[0].hasDestructiveAction = true
            guard await alert.present(for: window) == .alertFirstButtonReturn else { return }
            do {
                try host?.moveToTrash(url)
            } catch {
                await documents.presentError(error, title: "Couldn’t move “\(url.lastPathComponent)” to the Trash")
            }
        }
    }

    func hasUnsavedChanges(in item: URL) -> Bool { tabManager.tabs(in: item).contains(where: \.dirty) }
    func isSaving(in item: URL) -> Bool { documents.isSaving(in: item) }

    func itemWasRenamed(_ item: URL, to name: String) {
        documents.itemWasRenamed(item, to: name)
        sidebar.itemWasRenamed(item, to: name)
        autosaver.schedule()
    }

    func itemWasTrashed(_ item: URL) {
        documents.itemWasTrashed(item)
        sidebar.refresh()
    }

    @objc func saveDocument(_ sender: Any?) {
        let id = tabManager.activeTabID
        Task { await documents.save(id) }
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        let id = tabManager.activeTabID
        Task { await documents.saveAs(id) }
    }

    @objc func reopenClosedTab(_ sender: Any?) {
        Task { await documents.reopenClosedTab() }
    }

    /// Closes the window if there is nothing else left in it.
    @objc func closeTab(_ sender: Any?) {
        if tabManager.hasOnlyUntouchedUntitled { return window?.performClose(sender) ?? () }
        close([tabManager.activeTabID])
    }

    @objc func showInFinder(_ sender: Any?) {
        revealInFinder(id: tabManager.activeTabID)
    }

    @objc func showNextTab(_ sender: Any?) {
        tabManager.selectNextTab()
        tabsDidChange(focusEditor: true)
    }

    @objc func showPreviousTab(_ sender: Any?) {
        tabManager.selectPreviousTab()
        tabsDidChange(focusEditor: true)
    }

    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        if tabManager.selectTabShortcut(number: sender.tag) {
            tabsDidChange(focusEditor: true)
        }
    }

    @objc func copyAll(_ sender: Any?) {
        let content = tabManager.activeTab.content
        guard !content.isEmpty else { return }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(content, forType: .string) else { return }
        noticeView.show("Copied")
    }

    // These zoom an image instead of changing the text size, which wouldn't be visible.
    @objc func increaseTextSize(_ sender: Any?) {
        if let zoomable { zoomable.zoomIn() } else { updateFontSize(settings.fontSize + 1) }
    }

    @objc func decreaseTextSize(_ sender: Any?) {
        if let zoomable { zoomable.zoomOut() } else { updateFontSize(settings.fontSize - 1) }
    }

    @objc func resetTextSize(_ sender: Any?) {
        if let zoomable { zoomable.resetZoom() } else { updateFontSize(LettersDefaults.fontSize) }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let window, window.isVisible, window.attachedSheet == nil, quickOpenView.isHidden else { return false }
        switch menuItem.action {
        case #selector(saveDocument(_:)), #selector(saveDocumentAs(_:)):
            return !tabManager.activeTab.isImage && !documents.isSaving(tabManager.activeTabID)
        case #selector(reopenClosedTab(_:)):
            return !documents.closedTabs.isEmpty
        case #selector(toggleFileSidebar(_:)):
            menuItem.title = windowState.isSidebarVisible ? "Hide Sidebar" : "Show Sidebar"
            return true
        case #selector(toggleReading(_:)):
            let pane = activeEditorPane
            menuItem.title = pane?.canRead == true && pane?.isReading == false ? "View File" : "Edit File"
            return pane?.canRead == true
        case #selector(toggleFindBar(_:)):
            return isFindVisible || !tabManager.activeTab.isImage
        case #selector(showInFinder(_:)):
            return tabManager.activeTab.fileURL != nil
        case #selector(copyAll(_:)):
            return !tabManager.activeTab.content.isEmpty
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)):
            if isFindVisible, let page = activeEditorPane?.page { return !findBarView.query.isEmpty && !isMissing(in: page) }
            return isFindVisible ? !currentFindResult.matches.isEmpty : !tabManager.activeTab.isImage
        case #selector(showNextTab(_:)), #selector(showPreviousTab(_:)):
            return tabManager.tabs.count > 1
        case #selector(increaseTextSize(_:)):
            menuItem.title = zoomable == nil ? "Increase Font Size" : "Zoom In"
            return zoomable?.canZoomIn ?? (settings.fontSize < LettersDefaults.maxFontSize)
        case #selector(decreaseTextSize(_:)):
            menuItem.title = zoomable == nil ? "Decrease Font Size" : "Zoom Out"
            return zoomable?.canZoomOut ?? (settings.fontSize > LettersDefaults.minFontSize)
        case #selector(resetTextSize(_:)):
            menuItem.title = zoomable == nil ? "Reset Font Size" : "Default Size"
            return zoomable?.canZoomOut ?? (settings.fontSize != LettersDefaults.fontSize)
        default:
            return true
        }
    }

    private func close(_ ids: [UUID]) {
        Task { await documents.close(ids) }
    }

    private func revealInFinder(id: UUID) {
        guard let url = tabManager.tab(id: id)?.fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Find

    @objc func toggleFindBar(_ sender: Any?) {
        if !isFindVisible {
            showFindBar()
        } else if findBarView.isFieldFocused {
            hideFindBar()
        } else {
            findBarView.focusField()
        }
    }

    @objc func findNextMatch(_ sender: Any?) {
        stepFind(forward: true)
    }

    @objc func findPreviousMatch(_ sender: Any?) {
        stepFind(forward: false)
    }

    private func showFindBar() {
        // Pre-fill from a short single-line selection.
        guard let pane = activeEditorPane else { return }
        if let editor = pane.textView, case let selection = editor.selectedRange(), selection.length > 0, selection.length <= 120 {
            let selected = (editor.string as NSString).substring(with: selection)
            if !selected.contains(where: \.isNewline) {
                findBarView.query = selected
            }
        }
        findBarView.isHidden = false
        layOutContentTop()  // before scrolling to a match
        slideContent([findBarView, editorScrollView], from: FindBarView.height)
        rerunFind(preserveActiveIndex: false, selectAndScroll: !findBarView.query.isEmpty)
        findBarView.focusField()
    }

    private func hideFindBar() {
        guard isFindVisible else { return }
        findBarView.isHidden = true
        layOutContentTop()
        slideContent([editorScrollView], from: -FindBarView.height)
        currentFindResult = .empty
        activeTextView?.clearFindHighlights()
        window?.makeFirstResponder(activeView)
    }

    /// Moves views that are already laid out to their place, from this far above it.
    private func slideContent(_ views: [NSView], from offset: CGFloat) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = contentView.isFlipped ? -offset : offset
        slide.duration = 0.18
        slide.timingFunction = TabBarView.easeOut
        for view in views { view.layer?.add(slide, forKey: "slide") }
    }

    private func stepFind(forward: Bool) {
        guard isFindVisible else { return showFindBar() }
        if let page = activeEditorPane?.page { return find(in: page, forward: forward) }
        guard !currentFindResult.matches.isEmpty else { return }
        currentFindResult = FindEngine.step(result: currentFindResult, forward: forward)
        findBarView.update(result: currentFindResult)
        activeTextView?.applyFindHighlights(currentFindResult, selectAndScroll: true)
    }

    private func rerunFind(preserveActiveIndex: Bool, selectAndScroll: Bool) {
        let query = findBarView.query
        guard let textView = activeTextView, !query.isEmpty else {
            currentFindResult = .empty
            findBarView.update(result: .empty)
            activeTextView?.clearFindHighlights()
            if !query.isEmpty, let page = activeEditorPane?.page {
                // A page selects and scrolls to what it finds, so it is only searched while typing or stepping.
                if selectAndScroll { find(in: page, fromStart: true) } else { findBarView.update(isFound: !isMissing(in: page)) }
            }
            return
        }

        let text = textView.string
        if preserveActiveIndex, let oldIndex = currentFindResult.activeIndex {
            let matches = FindEngine.findMatches(in: text, query: query)
            currentFindResult = FindResult(query: query, matches: matches, activeIndex: matches.isEmpty ? nil : min(oldIndex, matches.count - 1))
        } else {
            currentFindResult = FindEngine.search(in: text, query: query, preferredCaretLocation: textView.selectedRange().location)
        }
        findBarView.update(result: currentFindResult)
        textView.applyFindHighlights(currentFindResult, selectAndScroll: selectAndScroll)
    }

    /// Whether the page was already searched without a match.
    private func isMissing(in page: HTMLPageView) -> Bool { page.missingQuery == findBarView.query }

    private func find(in page: HTMLPageView, forward: Bool = true, fromStart: Bool = false) {
        let query = findBarView.query
        guard !query.isEmpty else { return }
        Task {
            let isFound = await page.find(query, forward: forward, fromStart: fromStart)
            guard isFindVisible, activeEditorPane?.page === page, findBarView.query == query else { return }
            findBarView.update(isFound: isFound)
        }
    }

    // MARK: - Quick Open

    func toggleQuickOpen() {
        guard window?.attachedSheet == nil else { return }
        guard quickOpenView.isHidden else { return closeQuickOpen() }
        settingsPopover.close()
        quickOpenView.show(recent: recentFiles, current: tabManager.activeTab.fileURL, titleBarHeight: titleBarHeight)
    }

    /// Those shown in this window, then those opened in any window or still in a tab.
    private var recentFiles: [URL] {
        var paths: Set<String> = []
        return (shownFiles + RecentsMenu.urls + tabManager.tabs.compactMap(\.fileURL)).filter { url in
            !url.hasDirectoryPath && DocumentKind.isOpenable(fileName: url.lastPathComponent)
                && paths.insert(FileIdentity.key(for: url)).inserted && FileManager.default.fileExists(atPath: url.path)
        }
    }

    private func closeQuickOpen() {
        guard !quickOpenView.isHidden else { return }
        quickOpenView.hide()
        window?.makeFirstResponder(activeView)
    }

    func quickOpenDidRequestClose() { closeQuickOpen() }
    func quickOpenDidLoseFocus() { quickOpenView.hide() }

    func quickOpenDidChoose(_ url: URL) {
        closeQuickOpen()
        // A file from elsewhere may belong to another window.
        let isHere = tabManager.indexOfTab(linkedTo: url) != nil || folderURL.map { FileIdentity.contains($0, url) } == true
        if !isHere, let host { host.openFile(url) } else { openFiles(urls: [url]) }
    }

    // MARK: - Appearance & Settings

    private func applyTheme() {
        let appearance = Palette.appearance(for: settings.theme)
        NSApp.appearance = appearance
        settingsPopover.appearance = appearance
    }

    /// Only a window that isn't opaque shows what is behind it.
    private func applyGlassSidebar() {
        let isGlass = settings.glassSidebar
        window?.isOpaque = !isGlass
        window?.backgroundColor = isGlass ? .clear : Palette.bg
        placeSidebarGlass()
    }

    private func placeSidebarGlass() {
        let width = settings.glassSidebar ? splitViewController.edgeX : 0
        sidebarGlass.isHidden = width == 0
        sidebarGlass.frame = NSRect(x: 0, y: 0, width: width, height: rootView.bounds.height)
        rootView.canvasMinX = width
    }

    func toggleSettings() {
        if windowState.isSidebarVisible {
            settingsPopover.toggle(relativeTo: sidebar.settingsButton, opensUpwards: true)
        } else {
            settingsPopover.toggle(relativeTo: sidebarToggle ?? rootView, opensUpwards: false)
        }
    }

    private func updateFontSize(_ newSize: Int) {
        var next = settings
        next.fontSize = newSize
        settingsDidChange(next)
    }

    /// Updates only what changed; other editors pick up typography when they are shown. The settings popover
    /// always gets the result, whichever side made the change.
    func settingsDidChange(_ newSettings: Settings) {
        guard newSettings != settings else { return }
        adopt(newSettings)
        host?.settingsDidChange(newSettings, in: self)
    }

    /// Applies settings changed here or in another window.
    func adopt(_ newSettings: Settings) {
        guard newSettings != settings else { return }
        let old = settings
        settings = newSettings
        if settings.theme != old.theme {
            applyTheme()
        }
        if settings.glassSidebar != old.glassSidebar {
            applyGlassSidebar()
        }
        editorFont = FontResolver.resolve(settings: settings).font
        activeEditorPane?.update(tab: tabManager.activeTab, style: editorStyle)
        settingsPopover.update(settings: settings)
        autosaver.schedule()
    }

    // MARK: - Session

    func addNotes(_ notes: [TabRecord], closed: ClosedTabHistory, mustSave: Bool) throws {
        // Notes that are already here aren't added again, so they only come once they can be saved.
        if mustSave { try flushSession() }
        try documents.addNotes(notes, closed: closed) {
            do { try flushSession() } catch where !mustSave {}
        }
    }

    func flushSession() throws {
        try autosaver.flush()
    }

    /// Tabs without a file that have text.
    private var notes: [TabRecord] { tabManager.tabs.filter { $0.filePath == nil && !$0.content.isEmpty } }

    private func currentSession() -> SessionData {
        if !isMain, let window { windowState.frame = window.frameDescriptor }
        // Of a closed folder only the drafts are kept.
        let isClosedFolder = folderURL != nil && !windowState.isOpen
        let tabs = isClosedFolder ? notes : tabManager.tabs
        let activeIndex = isClosedFolder ? (tabs.firstIndex { $0.id == tabManager.activeTabID } ?? 0) : tabManager.activeIndex
        return SessionData.fromState(
            tabs: tabs,
            activeIndex: activeIndex,
            settings: settings,
            recentlyClosed: documents.closedTabs,
            window: windowState
        )
    }

    private func presentSessionLoadProblem() {
        let (title, text): (String, String)
        switch loadResult.status {
        case .recovered(let skipped) where skipped > 0:
            (title, text) = (
                "Some tabs couldn’t be restored",
                loadResult.damagedCopyURL == nil ? "The session file was missing and the backup was damaged." : "A copy of the damaged session was kept."
            )
        case .recovered:
            (title, text) = ("Session restored from backup", loadResult.damagedCopyURL == nil ? "The session file was missing." : "The session file was damaged. A copy was kept.")
        case .failed where loadResult.isSafeToSave:
            (title, text) = ("Couldn’t restore your session", "A copy of the damaged session was kept.")
        case .failed:
            (title, text) = ("Couldn’t restore your session", "Letters won’t overwrite it, so changes made now won’t be kept.")
        default:
            return
        }
        let file = loadResult.damagedCopyURL ?? sessionURL
        let alert = NSAlert(title, text, buttons: ["OK"])
        if FileManager.default.fileExists(atPath: file.path) { alert.addButton(withTitle: "Show in Finder") }
        Task {
            if await alert.present(for: window) == .alertSecondButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        }
    }

    private func presentSessionSaveFailure(_ error: any Error) {
        let alert = NSAlert("Couldn’t save your session", error.localizedDescription, buttons: ["Try Again", "Save a Copy…", "Ignore"])
        Task {
            switch await alert.present(for: window) {
            case .alertFirstButtonReturn: autosaver.retry()
            case .alertSecondButtonReturn: await saveSessionCopy()
            default: break
            }
        }
    }

    @discardableResult
    func saveSessionCopy() async -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Letters Session.json"
        let response = if let window, window.isVisible { await panel.beginSheetModal(for: window) } else { panel.runModal() }
        guard response == .OK, let url = panel.url else { return false }
        let session = currentSession()
        do {
            try await Task.detached { try SessionStore.save(session, to: url) }.value
            return true
        } catch {
            _ = await NSAlert(error: error).present(for: window)
            return false
        }
    }

    // MARK: - TabBarViewDelegate

    func tabBarDidSelectTab(id: UUID) {
        if tabManager.selectTab(id: id) {
            tabsDidChange(focusEditor: true)
        } else {
            window?.makeFirstResponder(activeView)
        }
    }

    func tabBarDidRequestKeepTab(id: UUID) {
        guard tabManager.keepTab(id: id) else { return }
        tabsDidChange()
        if let url = tabManager.tab(id: id)?.fileURL { documentWasOpened(url) }
    }

    func tabBarDidRequestCloseTab(id: UUID) {
        close([id])
    }

    func tabBarDidRequestCloseOtherTabs(keepingID: UUID) {
        close(tabManager.tabs.map(\.id).filter { $0 != keepingID })
    }

    func tabBarDidRequestSaveTab(id: UUID) {
        Task { await documents.save(id) }
    }

    func tabBarDidRequestRevealInFinder(id: UUID) {
        revealInFinder(id: id)
    }

    func tabBarDidMoveTab(id: UUID, toIndex index: Int) {
        guard tabManager.moveTab(id: id, to: index) else { return }
        tabsDidChange()
    }

    // MARK: - FindBarViewDelegate

    func findBarDidChangeQuery(_ query: String) {
        rerunFind(preserveActiveIndex: false, selectAndScroll: !query.isEmpty)
    }

    func findBarDidRequestNext() { stepFind(forward: true) }
    func findBarDidRequestPrevious() { stepFind(forward: false) }
    func findBarDidRequestClose() { hideFindBar() }

    // MARK: - NSWindowDelegate

    func windowDidResize(_ notification: Notification) {
        updateTabStripWidth()
    }

    // The reserved width depends on the full screen style, which can change after the last resize.
    func windowDidEnterFullScreen(_ notification: Notification) { updateTabStripWidth() }
    func windowDidExitFullScreen(_ notification: Notification) { updateTabStripWidth() }

    /// Where the toolbar's room for the tab strip starts: after the traffic lights and the sidebar button.
    private var tabStripMinX: CGFloat { window?.styleMask.contains(.fullScreen) == true ? 56 : 136 }
    /// The `+` button and its space, which are centered together with the strip.
    private static let newTabWidth: CGFloat = GlassButton.height + newTabGap
    private static let newTabGap: CGFloat = 8
    /// Kept free after the `+` button, to drag the window.
    private static let tabStripTrailing: CGFloat = 40

    /// Room for the tab strip: window width minus what is left of it (the buttons or the sidebar), `+` and margins.
    private func updateTabStripWidth() {
        guard let window else { return }
        let left = max(tabStripMinX, splitViewController.contentMinX + 25)
        tabBarView.availableWidth = max(120, window.frame.width - left - Self.newTabWidth - Self.tabStripTrailing)
        centerTabStrip(width: tabBarView.stripWidth)
    }

    /// The toolbar centers the strip in the window. With a space as wide as the sidebar before it, that is the middle
    /// of the text. A long strip has less room on its left, where the toolbar's buttons are, and moves left to keep the
    /// space after `+`.
    private func centerTabStrip(width: CGFloat, isAnimated: Bool = false) {
        guard let window else { return }
        let minX = splitViewController.contentMinX
        let room = window.frame.width - width - Self.newTabWidth
        let stripMinX = min((minX + room) / 2, room - Self.tabStripTrailing)
        let space = max(0, min(2 * stripMinX - room, stripMinX - tabStripMinX)).rounded()
        guard tabStripLeading.constant != space else { return }
        if isAnimated { tabStripLeading.animator().constant = space } else { tabStripLeading.constant = space }
    }

    // A question about a file that changed may have waited for this.
    func windowDidEndSheet(_ notification: Notification) { documents.askAboutActiveConflict() }
    func windowDidDeminiaturize(_ notification: Notification) { documents.askAboutActiveConflict() }

    func windowDidMove(_ notification: Notification) {
        if !isMain { autosaver.schedule() }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if !isMain { autosaver.schedule() }
    }

    var isOpen: Bool { windowState.isOpen }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        documents.askAboutActiveConflict()
        guard !windowState.isOpen else { return }
        windowState.isOpen = true
        autosaver.schedule()
    }

    /// Unsaved files are asked about first, except in the main window. Notes are kept: a folder's in its session,
    /// those of other windows in the main window.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let unsaved = tabManager.tabs.filter(\.dirty).map(\.id)
        guard !isMain else { return true }
        guard unsaved.isEmpty else {
            Task { if await documents.close(unsaved) { window?.performClose(nil) } }
            return false
        }
        do {
            if currentSession().hasDrafts {
                if folderURL != nil {
                    try autosaver.flush()
                } else {
                    try host?.keepNotes(notes, closed: documents.closedTabs, mustSave: !closesUnsaved)
                }
            }
            return true
        } catch {
            guard !closesUnsaved else { return true }
            Task { await askToCloseUnsaved(error) }
            return false
        }
    }

    /// The session can't be saved, which must not keep the window open for good.
    private func askToCloseUnsaved(_ error: any Error) async {
        let alert = NSAlert(
            "Couldn’t save your session", "\(error.localizedDescription) Notes in this window may be lost if you close it.",
            buttons: ["Cancel", "Close Anyway", "Save a Copy…"]
        )
        alert.buttons[1].hasDestructiveAction = true
        switch await alert.present(for: window) {
        case .alertSecondButtonReturn: break
        case .alertThirdButtonReturn: guard await saveSessionCopy() else { return }
        default: return
        }
        closesUnsaved = true
        window?.performClose(nil)
        closesUnsaved = false
    }

    func windowWillClose(_ notification: Notification) {
        // AppKit closes all windows on quitting. They stay open in their sessions, which are already saved.
        guard host?.isQuitting != true else { return }
        settingsPopover.close()
        quickOpenView.hide()
        windowState.isOpen = false
        if isMain {
            autosaver.schedule()
        } else if folderURL != nil, currentSession().hasDrafts {
            try? autosaver.flush()
        } else {
            autosaver.discard()
        }
        host?.windowDidClose(self)
    }
}
