import Cocoa
import LettersCore

private extension NSToolbarItem.Identifier {
    static let tabs = NSToolbarItem.Identifier("letters.tabs")
    static let newTab = NSToolbarItem.Identifier("letters.newTab")
}

private extension TabPresentation {
    init(_ tab: TabRecord) {
        self.init(id: tab.id, title: tab.title, filePath: tab.filePath, isDirty: tab.dirty)
    }
}

/// Coordinates the window: tab strip, editors, Find, status bar and settings. Documents and session
/// persistence are handled by `DocumentController` and `SessionAutosaver`.
final class MainWindowController: NSWindowController,
                                  NSWindowDelegate,
                                  NSToolbarDelegate,
                                  NSMenuItemValidation,
                                  TabBarViewDelegate,
                                  FindBarViewDelegate,
                                  SettingsPopoverDelegate,
                                  DocumentControllerDelegate {
    private static let frameAutosaveName = "LettersMainWindow"
    /// Above this size (UTF-16 units) statistics are counted in the background.
    private static let liveStatsLimit = 200_000

    private let loadResult: SessionLoadResult
    private let sessionURL: URL
    private let tabManager: TabManager
    private let documents: DocumentController
    private lazy var autosaver = makeAutosaver()
    private var settings: Settings
    private var editorFont: NSFont

    private let rootView = RootCanvasView()
    private let tabBarView = TabBarView()
    private let findBarView = FindBarView()
    private let findAccessory = NSTitlebarAccessoryViewController()
    private let editorScrollView = EditorScrollView()
    private let statusBarView = StatusBarView()
    private let settingsPopover: SettingsPopoverController

    private var currentFindResult: FindResult = .empty
    private var isFindVisible: Bool { !findAccessory.isHidden }

    /// One `EditorPane` per tab (created lazily on first display) preserves undo history,
    /// caret, selection, and scroll offset across tab switches.
    private var editorPanes: [UUID: EditorPane] = [:]
    private var mountedPaneID: UUID?

    /// Per tab: the latest statistics and the content revision they count.
    private var stats: [UUID: (revision: Int, stats: TextStats)] = [:]
    private var statsTask: Task<Void, Never>?

    init(sessionURL: URL = SessionStore.defaultSessionURL()) {
        let loaded = SessionStore.load(from: sessionURL)
        self.loadResult = loaded
        self.sessionURL = sessionURL
        self.settings = loaded.session.settings
        self.editorFont = FontResolver.resolve(settings: loaded.session.settings).font
        self.tabManager = TabManager(tabs: loaded.session.toTabRecords(), activeIndex: loaded.session.activeTab)
        self.documents = DocumentController(tabs: tabManager, closedTabs: loaded.session.recentlyClosed)
        self.settingsPopover = SettingsPopoverController(settings: loaded.session.settings)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: LettersDefaults.defaultWindowWidth, height: LettersDefaults.defaultWindowHeight),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.minSize = NSSize(width: LettersDefaults.minWindowWidth, height: LettersDefaults.minWindowHeight)
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = Palette.bg
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false

        super.init(window: window)
        window.delegate = self
        settingsPopover.delegate = self
        documents.delegate = self

        setupToolbar()
        setupLayout()
        restoreWindowFrame()
        updateTabStripWidth()
        applyTheme()
        syncAllUI(focusEditor: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Reports session restore problems and refreshes restored documents from disk.
    func didFinishLaunching() {
        presentSessionLoadProblem()
        Task { await documents.refreshRestoredTabs() }
    }

    // MARK: - Setup

    private func setupToolbar() {
        guard let window else { return }
        let toolbar = NSToolbar(identifier: "LettersToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [.tabs, .newTab]
        window.toolbarStyle = .unified
        window.toolbar = toolbar

        findBarView.delegate = self
        findAccessory.layoutAttribute = .bottom
        findAccessory.view = findBarView
        findAccessory.isHidden = true
        window.addTitlebarAccessoryViewController(findAccessory)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .tabs, .newTab, .flexibleSpace]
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
        case .tabs:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Tabs"
            item.view = tabBarView
            item.isBordered = false
            item.visibilityPriority = .high
            return item
        case .newTab:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "New Tab"
            // A plain container: an NSButton hosted directly gets the system glass platter.
            let button = FlatButton(
                symbolName: "plus",
                pointSize: 12,
                tooltip: "New Tab (⌘T)",
                diameter: TabBarView.height,
                target: self,
                action: #selector(newTab(_:))
            )
            let container = NSView()
            container.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(button)
            NSLayoutConstraint.activate([
                button.topAnchor.constraint(equalTo: container.topAnchor),
                button.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                button.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
                button.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            ])
            item.view = container
            item.isBordered = false
            item.visibilityPriority = .high
            return item
        default:
            return nil
        }
    }

    private func setupLayout() {
        guard let window else { return }
        rootView.onFileURLsDropped = { [weak self] urls in self?.openFiles(urls: urls) }
        rootView.onCancel = { [weak self] in self?.hideFindBar() }
        window.contentView = rootView

        tabBarView.delegate = self
        editorScrollView.translatesAutoresizingMaskIntoConstraints = false
        editorScrollView.drawsBackground = false
        editorScrollView.borderType = .noBorder
        editorScrollView.hasVerticalScroller = true
        editorScrollView.hasHorizontalScroller = false
        editorScrollView.autohidesScrollers = true
        editorScrollView.scrollerStyle = .overlay
        editorScrollView.automaticallyAdjustsContentInsets = true
        statusBarView.onCopyAll = { [weak self] in self?.copyAll(nil) }
        statusBarView.onSettingsToggle = { [weak self] in self?.toggleSettings() }

        rootView.addSubview(editorScrollView)
        rootView.addSubview(statusBarView)

        // The editor extends under the (glass) toolbar; its scroll view insets itself automatically.
        NSLayoutConstraint.activate([
            editorScrollView.topAnchor.constraint(equalTo: rootView.topAnchor),
            editorScrollView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            editorScrollView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            editorScrollView.bottomAnchor.constraint(equalTo: statusBarView.topAnchor),

            statusBarView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            statusBarView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            statusBarView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
        ])
    }

    /// AppKit autosaves the frame; the first launch centers the window.
    private func restoreWindowFrame() {
        guard let window else { return }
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
        let pane = EditorPane(tab: tab, font: editorFont, spellcheck: settings.spellcheck)
        pane.onTextChanged = { [weak self] tabID in self?.editorTextDidChange(tabID: tabID) }
        pane.onFileURLsDropped = { [weak self] urls in self?.openFiles(urls: urls) }
        editorPanes[tab.id] = pane
        return pane
    }

    private var activeEditorPane: EditorPane {
        ensureEditorPane(for: tabManager.activeTab)
    }

    private func discardPane(id: UUID) {
        editorPanes.removeValue(forKey: id)
        if mountedPaneID == id { mountedPaneID = nil }
        stats[id] = nil
    }

    /// Mounts the active tab's editor (focusing it when the tab changed). Typography changes reach
    /// editors lazily, when they are shown.
    private func mountActiveEditorPane(focus: Bool) {
        let active = tabManager.activeTab
        let pane = ensureEditorPane(for: active)
        pane.textView.apply(font: editorFont)
        pane.textView.apply(spellcheck: settings.spellcheck)

        var focus = focus
        if mountedPaneID != active.id {
            let clipView = editorScrollView.contentView
            let topInset = editorScrollView.contentInsets.top
            if let oldID = mountedPaneID, let oldPane = editorPanes[oldID] {
                oldPane.textView.clearFindHighlights()
                oldPane.savedScrollOffset = clipView.bounds.minY + topInset
            }
            // The text view may have missed window resizes while it was not shown.
            pane.textView.setFrameSize(NSSize(width: editorScrollView.contentSize.width, height: pane.textView.frame.height))
            editorScrollView.documentView = pane.textView
            clipView.scroll(to: NSPoint(x: 0, y: pane.savedScrollOffset - topInset))
            editorScrollView.reflectScrolledClipView(clipView)
            mountedPaneID = active.id
            statusBarView.resetCopied()
            focus = true
        }
        if focus {
            window?.makeFirstResponder(pane.textView)
        }
    }

    // MARK: - UI Synchronization

    /// Common follow-up after the tab list or the active tab changed.
    private func tabsDidChange(focusEditor: Bool = false) {
        syncAllUI(focusEditor: focusEditor)
        autosaver.schedule()
    }

    private func syncAllUI(focusEditor: Bool) {
        tabBarView.reload(tabs: tabManager.tabs.map(TabPresentation.init), activeID: tabManager.activeTabID)
        mountActiveEditorPane(focus: focusEditor)
        syncWindowDocumentState()
        syncStatusBar()
        if isFindVisible {
            rerunFind(preserveActiveIndex: false, selectAndScroll: false)
        }
    }

    private func syncWindowDocumentState() {
        guard let window else { return }
        let active = tabManager.activeTab
        if window.title != active.title { window.title = active.title }
        if window.representedURL != active.fileURL { window.representedURL = active.fileURL }
        if window.isDocumentEdited != active.dirty { window.isDocumentEdited = active.dirty }
    }

    /// Statistics are cached per tab revision. Large texts are counted from a snapshot in the background, debounced;
    /// until then the latest (possibly outdated) count of this tab is shown, or none.
    private func syncStatusBar() {
        let tab = tabManager.activeTab
        let id = tab.id
        let revision = tab.revision
        statsTask?.cancel()
        statusBarView.canCopy = !tab.content.isEmpty
        if let cached = stats[id], cached.revision == revision {
            return statusBarView.update(stats: cached.stats, editedAt: tab.editedAt)
        }
        let text = tab.content
        guard text.utf16.count > Self.liveStatsLimit else {
            let counted = TextStats.compute(for: text)
            stats[id] = (revision, counted)
            return statusBarView.update(stats: counted, editedAt: tab.editedAt)
        }
        statusBarView.update(stats: stats[id]?.stats, editedAt: tab.editedAt)
        statsTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let counted = await Task.detached(priority: .utility) { TextStats.compute(for: text) }.value
            guard let self, tabManager.index(of: id) != nil, stats[id]?.revision ?? -1 < revision else { return }
            stats[id] = (revision, counted)
            if tabManager.activeTabID == id {
                statusBarView.update(stats: counted, editedAt: tabManager.activeTab.editedAt)
            }
        }
    }

    private func editorTextDidChange(tabID: UUID) {
        guard let pane = editorPanes[tabID], let wasDirty = tabManager.tab(id: tabID)?.dirty else { return }
        tabManager.updateContent(id: tabID, content: pane.text)
        guard let tab = tabManager.tab(id: tabID) else { return }

        if tab.dirty != wasDirty {
            tabBarView.update(tab: TabPresentation(tab))
        }
        if tabID == tabManager.activeTabID {
            syncWindowDocumentState()
            syncStatusBar()
            if isFindVisible {
                rerunFind(preserveActiveIndex: true, selectAndScroll: false)
            }
        }
        autosaver.schedule()
    }

    // MARK: - DocumentControllerDelegate

    func documentsDidChange(replaced: Set<UUID>, removed: Set<UUID>) {
        removed.forEach(discardPane(id:))
        for id in replaced {
            // A replaced record (e.g. a reused Untitled tab) restarts its revision count.
            stats[id] = nil
            if let pane = editorPanes[id], let tab = tabManager.tab(id: id) {
                pane.textView.setPlainText(tab.content, font: editorFont)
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
        Task { await documents.runOpenPanel() }
    }

    func openFiles(urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task { await documents.open(urls) }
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

    @objc func closeTab(_ sender: Any?) {
        close([tabManager.activeTabID])
    }

    @objc func renameTab(_ sender: Any?) {
        tabBarView.beginRenaming(tabID: tabManager.activeTabID)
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
        statusBarView.showCopied()
    }

    @objc func increaseTextSize(_ sender: Any?) { updateFontSize(settings.fontSize + 1) }
    @objc func decreaseTextSize(_ sender: Any?) { updateFontSize(settings.fontSize - 1) }
    @objc func resetTextSize(_ sender: Any?) { updateFontSize(LettersDefaults.fontSize) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let window, window.isVisible, window.attachedSheet == nil else { return false }
        switch menuItem.action {
        case #selector(saveDocument(_:)), #selector(saveDocumentAs(_:)):
            return !documents.isSaving(tabManager.activeTabID)
        case #selector(reopenClosedTab(_:)):
            return !documents.closedTabs.isEmpty
        case #selector(showInFinder(_:)):
            return tabManager.activeTab.fileURL != nil
        case #selector(copyAll(_:)):
            return !tabManager.activeTab.content.isEmpty
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)):
            return !isFindVisible || !currentFindResult.matches.isEmpty
        case #selector(showNextTab(_:)), #selector(showPreviousTab(_:)):
            return tabManager.tabs.count > 1
        case #selector(increaseTextSize(_:)):
            return settings.fontSize < LettersDefaults.maxFontSize
        case #selector(decreaseTextSize(_:)):
            return settings.fontSize > LettersDefaults.minFontSize
        case #selector(resetTextSize(_:)):
            return settings.fontSize != LettersDefaults.fontSize
        default:
            return true
        }
    }

    private func close(_ ids: [UUID]) {
        Task { await documents.close(ids) }
    }

    private func selectTab(id: UUID) {
        if tabManager.selectTab(id: id) {
            tabsDidChange(focusEditor: true)
        } else {
            window?.makeFirstResponder(activeEditorPane.textView)
        }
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
        let editor = activeEditorPane.textView
        let selection = editor.selectedRange()
        if selection.length > 0, selection.length <= 120 {
            let selected = (editor.string as NSString).substring(with: selection)
            if !selected.contains(where: \.isNewline) {
                findBarView.query = selected
            }
        }
        findAccessory.isHidden = false
        rerunFind(preserveActiveIndex: false, selectAndScroll: !findBarView.query.isEmpty)
        findBarView.focusField()
    }

    private func hideFindBar() {
        guard isFindVisible else { return }
        findAccessory.isHidden = true
        currentFindResult = .empty
        activeEditorPane.textView.clearFindHighlights()
        window?.makeFirstResponder(activeEditorPane.textView)
    }

    private func stepFind(forward: Bool) {
        guard isFindVisible else { return showFindBar() }
        guard !currentFindResult.matches.isEmpty else { return }
        currentFindResult = FindEngine.step(result: currentFindResult, forward: forward)
        findBarView.update(result: currentFindResult)
        activeEditorPane.textView.applyFindHighlights(currentFindResult, selectAndScroll: true)
    }

    private func rerunFind(preserveActiveIndex: Bool, selectAndScroll: Bool) {
        let query = findBarView.query
        let pane = activeEditorPane

        if query.isEmpty {
            currentFindResult = .empty
            findBarView.update(result: .empty)
            pane.textView.clearFindHighlights()
            return
        }

        let text = pane.text
        if preserveActiveIndex, let oldIndex = currentFindResult.activeIndex {
            let matches = FindEngine.findMatches(in: text, query: query)
            currentFindResult = FindResult(query: query, matches: matches, activeIndex: matches.isEmpty ? nil : min(oldIndex, matches.count - 1))
        } else {
            currentFindResult = FindEngine.search(in: text, query: query, preferredCaretLocation: pane.caretLocation)
        }
        findBarView.update(result: currentFindResult)
        pane.textView.applyFindHighlights(currentFindResult, selectAndScroll: selectAndScroll)
    }

    // MARK: - Appearance & Settings

    private func applyTheme() {
        let appearance = Palette.appearance(for: settings.theme)
        NSApp.appearance = appearance
        settingsPopover.appearance = appearance
    }

    func toggleSettings() {
        settingsPopover.toggle(relativeTo: statusBarView.settingsAnchorView)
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
        let old = settings
        settings = newSettings
        if settings.theme != old.theme {
            applyTheme()
        }
        let font = FontResolver.resolve(settings: settings).font
        if font != editorFont {
            editorFont = font
            mountedPaneID.flatMap { editorPanes[$0] }?.textView.apply(font: font)
        }
        if settings.spellcheck != old.spellcheck {
            mountedPaneID.flatMap { editorPanes[$0] }?.textView.apply(spellcheck: settings.spellcheck)
        }
        settingsPopover.update(settings: settings)
        autosaver.schedule()
    }

    // MARK: - Session

    func flushSession() throws {
        try autosaver.flush()
    }

    private func currentSession() -> SessionData {
        SessionData.fromState(
            tabs: tabManager.tabs,
            activeIndex: tabManager.activeIndex,
            settings: settings,
            recentlyClosed: documents.closedTabs
        )
    }

    private func presentSessionLoadProblem() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch loadResult.status {
        case .recovered(let skipped) where skipped > 0:
            alert.messageText = "Some tabs couldn’t be restored"
            alert.informativeText = "A copy of the damaged session was kept."
        case .recovered:
            alert.messageText = "Session restored from backup"
            alert.informativeText = loadResult.damagedCopyURL == nil ? "The session file was missing." : "The session file was damaged. A copy was kept."
        case .failed where loadResult.isSafeToSave:
            alert.messageText = "Couldn’t restore your session"
            alert.informativeText = "A copy of the damaged session was kept."
        case .failed:
            alert.messageText = "Couldn’t restore your session"
            alert.informativeText = "Letters won’t overwrite it, so changes made now won’t be kept."
        default:
            return
        }
        let file = loadResult.damagedCopyURL ?? sessionURL
        alert.addButton(withTitle: "OK")
        if FileManager.default.fileExists(atPath: file.path) { alert.addButton(withTitle: "Show in Finder") }
        Task {
            if await alert.present(for: window) == .alertSecondButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        }
    }

    private func presentSessionSaveFailure(_ error: any Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn’t save your session"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "Try Again")
        alert.addButton(withTitle: "Save a Copy…")
        alert.addButton(withTitle: "Ignore")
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
        selectTab(id: id)
    }

    func tabBarDidRequestCloseTab(id: UUID) {
        close([id])
    }

    func tabBarDidRequestCloseOtherTabs(keepingID: UUID) {
        close(tabManager.tabs.map(\.id).filter { $0 != keepingID })
    }

    func tabBarDidRenameTab(id: UUID, newTitle: String) {
        guard tabManager.renameTab(id: id, to: newTitle) else { return }
        tabsDidChange()
    }

    func tabBarDidEndRenaming() {
        // Return focus to the editor unless the user already clicked somewhere else.
        guard let window else { return }
        if window.firstResponder === window || window.firstResponder == nil {
            window.makeFirstResponder(activeEditorPane.textView)
        }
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

    /// Room for the tab strip: window width minus traffic lights, the `+` button and margins.
    private func updateTabStripWidth() {
        guard let window else { return }
        let reserved: CGFloat = window.styleMask.contains(.fullScreen) ? 90 : 170
        tabBarView.availableWidth = max(120, window.frame.width - reserved)
    }

    func windowWillClose(_ notification: Notification) {
        settingsPopover.close()
    }
}
