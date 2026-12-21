import Cocoa

private extension NSToolbarItem.Identifier {
    static let tabs = NSToolbarItem.Identifier("letters.core.tabs")
    static let newTab = NSToolbarItem.Identifier("letters.core.newTab")
}

/// Coordinates the main window: unified toolbar tab strip, lazy per-tab editors, Find bar,
/// status bar, and settings popover. All state and I/O live in `CoreBridge` and `DocumentController`.
@MainActor
final class MainWindowController: NSWindowController,
                                  NSWindowDelegate,
                                  NSToolbarDelegate,
                                  NSMenuItemValidation,
                                  TabBarViewDelegate,
                                  FindBarViewDelegate,
                                  DocumentControllerDelegate {
    private static let frameAutosaveName = "LettersCoreMainWindow"
    /// Above this size (UTF-16 code units) word count runs asynchronously off the main actor.
    private static let liveStatsLimit = 200_000
    private static let copyFeedbackDuration: Duration = .milliseconds(1500)

    private let core: CoreBridge
    private let documents: DocumentController
    private var editorFont: NSFont

    private let rootView = RootCanvasView()
    private let tabBarView = TabBarView()
    private let findBarView = FindBarView()
    private let findAccessory = NSTitlebarAccessoryViewController()
    private let editorScrollView = NSScrollView()
    private let statusBarView = StatusBarView()
    private let settingsPopover: SettingsPopoverController

    private var currentFindResult: FindResult = .empty()
    private var isFindVisible: Bool { !findAccessory.isHidden }

    /// One `EditorPane` per tab (created lazily on first display) preserves undo history,
    /// caret, selection, and scroll offset across tab switches.
    private var editorPanes: [UInt64: EditorPane] = [:]
    private var mountedPaneID: UInt64?

    /// Cached word counts per tab revision.
    private var wordCounts: [UInt64: (revision: UInt64, words: Int)] = [:]
    private var wordCountTask: Task<Void, Never>?

    /// Tab currently showing transient checkmark confirmation after Copy All.
    private var copyFeedbackTabID: UInt64?
    private var copyFeedbackTask: Task<Void, Never>?

    var hasAttachedSheet: Bool {
        window?.attachedSheet != nil
    }

    init(core: CoreBridge) {
        self.core = core
        self.documents = DocumentController(core: core)
        let initialSettings = core.settingsSnapshot()
        self.editorFont = FontResolver.resolve(for: initialSettings).font
        self.settingsPopover = SettingsPopoverController(settings: initialSettings)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: EditorDefaults.defaultWindowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.minSize = EditorDefaults.minWindowSize
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = Palette.bg
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false

        super.init(window: window)
        window.delegate = self
        documents.delegate = self
        core.onSaveFailure = { [weak self] message in
            self?.presentSessionSaveFailure(message)
        }

        setupToolbar()
        setupLayout()
        setupSettingsCallbacks()
        restoreWindowFrame()
        updateTabStripWidth()
        applyTheme()
        syncAllUI(focusEditor: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - Lifecycle Helpers (for AppDelegate)

    func showAndFocus() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Reports session restore problems and refreshes restored file-backed tabs from disk.
    func didFinishLaunching() {
        presentSessionLoadProblem()
        Task { await documents.refreshRestoredTabs() }
    }

    func openFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task { await documents.open(urls) }
    }

    func flushSession() throws {
        try core.flushSaveSync()
    }

    func presentSaveSessionCopyPanel(completion: @escaping @MainActor (Bool) -> Void) {
        Task {
            let saved = await saveSessionCopy()
            completion(saved)
        }
    }

    // MARK: - Setup

    private func setupToolbar() {
        guard let window else { return }
        let toolbar = NSToolbar(identifier: "LettersCoreToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbarStyle = .unified
        window.toolbar = toolbar

        findBarView.delegate = self
        findAccessory.layoutAttribute = .bottom
        findAccessory.view = findBarView
        findAccessory.isHidden = true
        window.addTitlebarAccessoryViewController(findAccessory)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.tabs, .newTab, .flexibleSpace]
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
        rootView.onFileDrop = { [weak self] urls in self?.openFiles(urls) }
        rootView.onEscape = { [weak self] in self?.handleEscape() ?? false }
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

        statusBarView.onCopyAllRequested = { [weak self] in
            self?.copyAll(nil)
        }
        statusBarView.onSettingsRequested = { [weak self] anchor in
            self?.toggleSettings(relativeTo: anchor)
        }

        rootView.addSubview(editorScrollView)
        rootView.addSubview(statusBarView)

        // The editor extends under the unified toolbar; its scroll view insets itself automatically.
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

    private func setupSettingsCallbacks() {
        settingsPopover.onThemeChange = { [weak self] theme in
            guard let self else { return }
            self.core.setTheme(theme)
            self.applyTheme()
            self.settingsPopover.sync(settings: self.core.settingsSnapshot())
            self.core.scheduleSave()
        }
        settingsPopover.onFontSizeChange = { [weak self] size in
            guard let self else { return }
            self.core.setFontSize(size)
            self.applyTypographyAndSyncSettings()
        }
        settingsPopover.onFontPresetChange = { [weak self] preset in
            guard let self else { return }
            self.core.setFontPreset(preset)
            self.applyTypographyAndSyncSettings()
        }
        settingsPopover.onCustomFontChange = { [weak self] custom in
            guard let self else { return }
            self.core.setCustomFont(custom)
            self.applyTypographyAndSyncSettings()
        }
        settingsPopover.onSpellcheckChange = { [weak self] enabled in
            guard let self else { return }
            self.core.setSpellcheck(enabled)
            if let mountedPaneID = self.mountedPaneID {
                self.editorPanes[mountedPaneID]?.textView.apply(spellcheck: enabled)
            }
            self.settingsPopover.sync(settings: self.core.settingsSnapshot())
            self.core.scheduleSave()
        }
    }

    private func restoreWindowFrame() {
        guard let window else { return }
        if !window.setFrameUsingName(Self.frameAutosaveName) {
            window.center()
        }
        window.setFrameAutosaveName(Self.frameAutosaveName)
    }

    // MARK: - Editor Panes

    @discardableResult
    private func ensureEditorPane(id: UInt64) -> EditorPane {
        if let existing = editorPanes[id] { return existing }
        let pane = EditorPane(
            tabID: id,
            content: core.tabContent(id: id),
            font: editorFont,
            spellcheck: core.spellcheck
        )
        pane.onTextChanged = { [weak self] tabID in self?.editorTextDidChange(tabID: tabID) }
        pane.onFileDrop = { [weak self] urls in self?.openFiles(urls) }
        editorPanes[id] = pane
        return pane
    }

    private var activeEditorPane: EditorPane? {
        let id = core.activeTabID
        guard id != 0 else { return nil }
        return ensureEditorPane(id: id)
    }

    private func discardPane(id: UInt64) {
        editorPanes.removeValue(forKey: id)
        if mountedPaneID == id { mountedPaneID = nil }
        wordCounts[id] = nil
    }

    private func pruneClosedPanes(keeping liveIDs: Set<UInt64>) {
        for id in Array(editorPanes.keys) where !liveIDs.contains(id) {
            discardPane(id: id)
        }
        for id in Array(wordCounts.keys) where !liveIDs.contains(id) {
            wordCounts.removeValue(forKey: id)
        }
    }

    /// Mounts the active tab's editor (focusing it when the tab changed). Typography and spellcheck
    /// updates reach other editors lazily when they are shown.
    private func mountActiveEditorPane(focus: Bool) {
        let activeID = core.activeTabID
        guard activeID != 0 else { return }

        let pane = ensureEditorPane(id: activeID)
        pane.apply(font: editorFont, spellcheck: core.spellcheck)

        var shouldFocus = focus
        if mountedPaneID != activeID {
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
            mountedPaneID = activeID
            shouldFocus = true
        }
        if shouldFocus {
            window?.makeFirstResponder(pane.textView)
        }
    }

    // MARK: - UI Synchronization

    private func tabsDidChange(focusEditor: Bool = false) {
        syncAllUI(focusEditor: focusEditor)
        core.scheduleSave()
    }

    private func syncAllUI(focusEditor: Bool) {
        let tabs = core.tabsSnapshot()
        let activeID = core.activeTabID

        pruneClosedPanes(keeping: Set(tabs.map(\.id)))
        tabBarView.reload(tabs: tabs, activeTabID: activeID == 0 ? nil : activeID)
        mountActiveEditorPane(focus: focusEditor)
        syncWindowDocumentState()
        syncStatusBar()
        if isFindVisible {
            rerunFind(preserveActiveIndex: false, selectAndScroll: false)
        }
    }

    private func syncWindowDocumentState() {
        guard let window, let active = core.activeTab else { return }
        if window.title != active.title { window.title = active.title }
        if window.representedURL != active.fileURL { window.representedURL = active.fileURL }
        if window.isDocumentEdited != active.isDirty { window.isDocumentEdited = active.isDirty }
    }

    private var activeTabHasContent: Bool {
        let id = core.activeTabID
        guard id != 0 else { return false }
        if let pane = editorPanes[id] {
            return pane.hasContent
        }
        return core.tabUtf16Length(id: id) > 0
    }

    private func syncCopyButton() {
        let id = core.activeTabID
        statusBarView.updateCopyButton(
            hasContent: activeTabHasContent,
            copied: id != 0 && copyFeedbackTabID == id
        )
    }

    private func showCopyFeedback(for tabID: UInt64) {
        copyFeedbackTask?.cancel()
        copyFeedbackTabID = tabID
        syncCopyButton()
        if let window {
            NSAccessibility.post(
                element: window,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: "Copied",
                    .priority: NSAccessibilityPriorityLevel.low.rawValue,
                ]
            )
        }
        copyFeedbackTask = Task { [weak self] in
            try? await Task.sleep(for: Self.copyFeedbackDuration)
            guard !Task.isCancelled, let self, self.copyFeedbackTabID == tabID else { return }
            self.clearCopyFeedback()
        }
    }

    private func clearCopyFeedback() {
        copyFeedbackTask?.cancel()
        copyFeedbackTask = nil
        guard copyFeedbackTabID != nil else { return }
        copyFeedbackTabID = nil
        syncCopyButton()
    }

    /// Word counts are cached per `(tabID, revision)`. Large files (> 200k UTF-16 units) are counted
    /// asynchronously in Rust off the main actor after a short debounce.
    private func syncStatusBar() {
        guard let tab = core.activeTab else {
            statusBarView.update(words: nil, editedAt: nil)
            statusBarView.updateCopyButton(hasContent: false, copied: false)
            return
        }
        syncCopyButton()
        let id = tab.id
        let revision = tab.revision
        wordCountTask?.cancel()

        if let cached = wordCounts[id], cached.revision == revision {
            statusBarView.update(words: cached.words, editedAt: tab.editedAt)
            return
        }

        if core.tabUtf16Length(id: id) <= Self.liveStatsLimit {
            let count = core.wordCountSync(id: id)
            wordCounts[id] = (revision, count)
            statusBarView.update(words: count, editedAt: tab.editedAt)
            return
        }

        statusBarView.update(words: wordCounts[id]?.words, editedAt: tab.editedAt)
        wordCountTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            let count = await self.core.wordCountAsync(id: id)
            guard !Task.isCancelled, self.core.index(of: id) != nil else { return }
            if let existing = self.wordCounts[id], existing.revision > revision {
                return
            }
            self.wordCounts[id] = (revision, count)
            if let active = self.core.activeTab, active.id == id {
                self.statusBarView.update(words: count, editedAt: active.editedAt)
            }
        }
    }

    private func editorTextDidChange(tabID: UInt64) {
        guard let pane = editorPanes[tabID],
              let wasDirty = core.tabSnapshot(id: tabID)?.isDirty else { return }
        _ = core.setTabContent(id: tabID, content: pane.text)
        if copyFeedbackTabID == tabID {
            clearCopyFeedback()
        }
        guard let tab = core.tabSnapshot(id: tabID) else { return }

        if tab.isDirty != wasDirty {
            tabBarView.update(tab: tab)
        }
        if tabID == core.activeTabID {
            syncWindowDocumentState()
            syncStatusBar()
            if isFindVisible {
                rerunFind(preserveActiveIndex: true, selectAndScroll: false)
            }
        }
        core.scheduleSave()
    }

    // MARK: - DocumentControllerDelegate

    func documentsDidChange(replaced: Set<UInt64>, removed: Set<UInt64>) {
        if let feedbackID = copyFeedbackTabID, replaced.contains(feedbackID) || removed.contains(feedbackID) {
            clearCopyFeedback()
        }
        removed.forEach(discardPane(id:))
        let spellcheck = core.spellcheck
        for id in replaced {
            wordCounts[id] = nil
            if let pane = editorPanes[id], core.index(of: id) != nil {
                pane.textView.setPlainText(core.tabContent(id: id), font: editorFont, spellcheck: spellcheck)
            }
        }
        tabsDidChange()
    }

    // MARK: - Actions (Responder Chain & AppDelegate)

    @objc func newTab(_ sender: Any?) {
        tabBarView.commitRenameIfNeeded()
        _ = core.newTab()
        tabsDidChange(focusEditor: true)
    }

    @objc func openDocument(_ sender: Any?) {
        Task { await documents.runOpenPanel() }
    }

    @objc func reopenClosedTab(_ sender: Any?) {
        Task { await documents.reopenClosedTab() }
    }

    @objc func saveDocument(_ sender: Any?) {
        let id = core.activeTabID
        guard id != 0 else { return }
        Task { await documents.save(tabID: id) }
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        let id = core.activeTabID
        guard id != 0 else { return }
        Task { await documents.saveAs(tabID: id) }
    }

    @objc func renameTab(_ sender: Any?) {
        let id = core.activeTabID
        guard id != 0 else { return }
        tabBarView.beginRename(tabID: id)
    }

    @objc func showInFinder(_ sender: Any?) {
        let id = core.activeTabID
        guard id != 0 else { return }
        documents.revealInFinder(tabID: id)
    }

    @objc func closeTab(_ sender: Any?) {
        let id = core.activeTabID
        guard id != 0 else { return }
        close(tabIDs: [id])
    }

    @objc func showNextTab(_ sender: Any?) {
        tabBarView.commitRenameIfNeeded()
        if core.selectNextTab() {
            tabsDidChange(focusEditor: true)
        }
    }

    @objc func showPreviousTab(_ sender: Any?) {
        tabBarView.commitRenameIfNeeded()
        if core.selectPreviousTab() {
            tabsDidChange(focusEditor: true)
        }
    }

    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        tabBarView.commitRenameIfNeeded()
        if core.selectTabShortcut(sender.tag) {
            tabsDidChange(focusEditor: true)
        }
    }

    @objc func increaseTextSize(_ sender: Any?) {
        _ = core.zoomIn()
        applyTypographyAndSyncSettings()
    }

    @objc func decreaseTextSize(_ sender: Any?) {
        _ = core.zoomOut()
        applyTypographyAndSyncSettings()
    }

    @objc func resetTextSize(_ sender: Any?) {
        _ = core.zoomReset()
        applyTypographyAndSyncSettings()
    }

    @objc func copyAll(_ sender: Any?) {
        let tabID = core.activeTabID
        guard tabID != 0 else { return }
        let content = editorPanes[tabID]?.text ?? core.tabContent(id: tabID)
        guard !content.isEmpty else { return }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(content, forType: .string) else { return }

        showCopyFeedback(for: tabID)
    }

    @objc func showSettings(_ sender: Any?) {
        toggleSettings(relativeTo: statusBarView.settingsAnchorView)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let window, window.isVisible, window.attachedSheet == nil else { return false }
        switch menuItem.action {
        case #selector(saveDocument(_:)), #selector(saveDocumentAs(_:)):
            return !documents.isSaving(tabID: core.activeTabID)
        case #selector(reopenClosedTab(_:)):
            return core.closedTabCount > 0
        case #selector(showInFinder(_:)):
            return core.activeTab?.filePath != nil
        case #selector(copyAll(_:)):
            return activeTabHasContent
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)):
            return !isFindVisible || !currentFindResult.matches.isEmpty
        case #selector(showNextTab(_:)), #selector(showPreviousTab(_:)):
            return core.tabCount > 1
        case #selector(selectTabByNumber(_:)):
            if menuItem.tag == 9 { return core.tabCount > 0 }
            return menuItem.tag >= 1 && menuItem.tag <= core.tabCount
        case #selector(increaseTextSize(_:)):
            return core.fontSize < EditorDefaults.maxFontSize
        case #selector(decreaseTextSize(_:)):
            return core.fontSize > EditorDefaults.minFontSize
        case #selector(resetTextSize(_:)):
            return core.fontSize != EditorDefaults.fontSize
        default:
            return true
        }
    }

    private func close(tabIDs: [UInt64]) {
        tabBarView.commitRenameIfNeeded()
        Task { await documents.close(tabIDs: tabIDs) }
    }

    private func selectTab(id: UInt64) {
        if core.selectTab(id: id) {
            tabsDidChange(focusEditor: true)
        } else if let pane = activeEditorPane {
            window?.makeFirstResponder(pane.textView)
        }
    }

    // MARK: - Find

    @objc func toggleFindBar(_ sender: Any?) {
        if !isFindVisible {
            showFindBar()
        } else if findBarView.isSearchFieldFocused {
            hideFindBar()
        } else {
            findBarView.focusSearchField()
        }
    }

    @objc func findNextMatch(_ sender: Any?) {
        stepFind(forward: true)
    }

    @objc func findPreviousMatch(_ sender: Any?) {
        stepFind(forward: false)
    }

    private func handleEscape() -> Bool {
        guard isFindVisible else { return false }
        hideFindBar()
        return true
    }

    private func showFindBar() {
        // Pre-fill from a short single-line selection.
        if let editor = activeEditorPane?.textView {
            let selection = editor.selectedRange()
            if selection.length > 0, selection.length <= 120 {
                let selected = (editor.string as NSString).substring(with: selection)
                if !selected.contains(where: \.isNewline) {
                    findBarView.query = selected
                }
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        findAccessory.isHidden = false
        CATransaction.commit()

        rerunFind(preserveActiveIndex: false, selectAndScroll: !findBarView.query.isEmpty)
        findBarView.focusSearchField()
    }

    private func hideFindBar() {
        guard isFindVisible else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        findAccessory.isHidden = true
        CATransaction.commit()

        currentFindResult = .empty()
        if let pane = activeEditorPane {
            pane.textView.clearFindHighlights()
            window?.makeFirstResponder(pane.textView)
        }
    }

    private func stepFind(forward: Bool) {
        guard isFindVisible else { return showFindBar() }
        guard !currentFindResult.matches.isEmpty else { return }
        currentFindResult = currentFindResult.stepping(forward: forward)
        findBarView.update(result: currentFindResult)
        activeEditorPane?.textView.updateFindHighlights(currentFindResult, selectAndScroll: true)
    }

    private func rerunFind(preserveActiveIndex: Bool, selectAndScroll: Bool) {
        let query = findBarView.query
        guard let pane = activeEditorPane else { return }

        if query.isEmpty {
            currentFindResult = .empty()
            findBarView.update(result: currentFindResult)
            pane.textView.clearFindHighlights()
            return
        }

        let found = core.findInTab(id: pane.tabID, query: query, preferredCaretUTF16: pane.caretLocation)
        if preserveActiveIndex, let oldIndex = currentFindResult.activeIndex {
            let clamped = found.matches.isEmpty ? nil : min(oldIndex, found.matches.count - 1)
            currentFindResult = FindResult(query: query, matches: found.matches, activeIndex: clamped)
        } else {
            currentFindResult = found
        }
        findBarView.update(result: currentFindResult)
        pane.textView.updateFindHighlights(currentFindResult, selectAndScroll: selectAndScroll)
    }

    // MARK: - Appearance & Settings

    private func applyTheme() {
        let appearance = Palette.appearance(for: core.theme)
        NSApp.appearance = appearance
        settingsPopover.appearance = appearance
        rootView.needsDisplay = true
    }

    private func toggleSettings(relativeTo anchor: NSView) {
        settingsPopover.toggle(relativeTo: anchor, settings: core.settingsSnapshot())
    }

    private func applyTypographyAndSyncSettings() {
        let snapshot = core.settingsSnapshot()
        let font = FontResolver.resolve(for: snapshot).font
        if font != editorFont {
            editorFont = font
            if let mountedPaneID {
                editorPanes[mountedPaneID]?.textView.apply(font: font)
            }
        }
        settingsPopover.sync(settings: snapshot)
        core.scheduleSave()
    }

    // MARK: - Session Alerts & Export

    private func presentSessionLoadProblem() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch core.loadStatus {
        case .recovered(let skipped) where skipped > 0:
            alert.messageText = "Some tabs couldn’t be restored"
            alert.informativeText = "A copy of the damaged session was kept."
        case .recovered:
            alert.messageText = "Session restored from backup"
            alert.informativeText = core.damagedCopyURL == nil
                ? "The session file was missing."
                : "The session file was damaged. A copy was kept."
        case .failed where core.isSafeToSave:
            alert.messageText = "Couldn’t restore your session"
            alert.informativeText = "A copy of the damaged session was kept."
        case .failed:
            alert.messageText = "Couldn’t restore your session"
            alert.informativeText = "Letters won’t overwrite it, so changes made now won’t be kept."
        default:
            return
        }
        let file = core.damagedCopyURL ?? core.sessionURL
        alert.addButton(withTitle: "OK")
        if let file, FileManager.default.fileExists(atPath: file.path) {
            alert.addButton(withTitle: "Show in Finder")
        }
        Task {
            if await alert.present(for: window) == .alertSecondButtonReturn, let file {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        }
    }

    private func presentSessionSaveFailure(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn’t save your session"
        alert.informativeText = message
        alert.addButton(withTitle: "Try Again")
        alert.addButton(withTitle: "Save a Copy…")
        alert.addButton(withTitle: "Ignore")
        Task {
            switch await alert.present(for: window) {
            case .alertFirstButtonReturn:
                core.retrySave()
            case .alertSecondButtonReturn:
                _ = await saveSessionCopy()
            default:
                break
            }
        }
    }

    @discardableResult
    func saveSessionCopy() async -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Letters Session.json"
        let response: NSApplication.ModalResponse = if let window, window.isVisible {
            await panel.beginSheetModal(for: window)
        } else {
            panel.runModal()
        }
        guard response == .OK, let url = panel.url else { return false }
        do {
            try await core.saveSessionCopyAsync(to: url)
            return true
        } catch {
            _ = await NSAlert(error: error).present(for: window)
            return false
        }
    }

    // MARK: - TabBarViewDelegate

    func tabBarDidSelectTab(id: UInt64) {
        selectTab(id: id)
    }

    func tabBarDidRequestNewTab() {
        newTab(nil)
    }

    func tabBarDidRequestCloseTab(id: UInt64) {
        close(tabIDs: [id])
    }

    func tabBarDidRequestCloseOtherTabs(keepingID: UInt64) {
        let otherIDs = core.tabsSnapshot().map(\.id).filter { $0 != keepingID }
        close(tabIDs: otherIDs)
    }

    func tabBarDidRenameTab(id: UInt64, to title: String) {
        if core.renameTab(id: id, to: title) {
            tabsDidChange()
        }
    }

    func tabBarDidEndRenaming() {
        if let window, window.firstResponder === window || window.firstResponder == nil,
           let pane = activeEditorPane {
            window.makeFirstResponder(pane.textView)
        }
    }

    func tabBarDidRequestSaveTab(id: UInt64) {
        Task { await documents.save(tabID: id) }
    }

    func tabBarDidRequestRevealTab(id: UInt64) {
        documents.revealInFinder(tabID: id)
    }

    func tabBarDidMoveTab(id: UInt64, to index: Int) {
        guard core.moveTab(id: id, to: index) else { return }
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

    func windowDidEnterFullScreen(_ notification: Notification) {
        updateTabStripWidth()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        updateTabStripWidth()
    }

    /// Room for the tab strip: window width minus traffic lights, the `+` button, and margins.
    private func updateTabStripWidth() {
        guard let window else { return }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        let reserved: CGFloat = isFullScreen ? 90 : 170
        tabBarView.updateAvailableWidth(max(120, window.frame.width - reserved))
    }

    func windowWillClose(_ notification: Notification) {
        clearCopyFeedback()
        settingsPopover.close()
    }
}
