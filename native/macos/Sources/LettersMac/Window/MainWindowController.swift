import Cocoa

/// Coordinates the main window: flat tab bar, shared editor scroll view, bottom bar, and settings popover.
@MainActor
final class MainWindowController: NSWindowController,
                                  NSWindowDelegate,
                                  NSMenuItemValidation,
                                  TabBarViewDelegate,
                                  SettingsPopoverDelegate {
    private static let frameAutosaveName = "LettersCoreMainWindow"

    private let core: CoreBridge
    private var editorFont: NSFont

    private let rootView = RootCanvasView()
    private let tabBarView = TabBarView()
    private let editorScrollView = NSScrollView()
    private let bottomBarView = BottomBarView()
    private let settingsPopover: SettingsPopoverController

    /// One `EditorPane` per tab (created lazily on display) preserves undo stack and scroll position.
    private var editorPanes: [UInt64: EditorPane] = [:]
    private var mountedPaneID: UInt64?

    init(core: CoreBridge) {
        self.core = core
        let initialTheme = core.theme
        let initialFontSize = core.fontSize
        self.editorFont = NSFont.systemFont(ofSize: CGFloat(initialFontSize))
        self.settingsPopover = SettingsPopoverController(theme: initialTheme, fontSize: initialFontSize)

        let window = NSWindow(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: EditorDefaults.defaultWindowWidth,
                height: EditorDefaults.defaultWindowHeight
            ),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: true
        )
        window.minSize = NSSize(
            width: EditorDefaults.minWindowWidth,
            height: EditorDefaults.minWindowHeight
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = Palette.bg
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false

        super.init(window: window)
        window.delegate = self
        tabBarView.delegate = self
        settingsPopover.delegate = self

        setupLayout()
        restoreWindowFrame()
        applyTheme()
        syncUI(focusEditor: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - Setup

    private func setupLayout() {
        guard let window else { return }
        window.contentView = rootView

        editorScrollView.translatesAutoresizingMaskIntoConstraints = false
        editorScrollView.drawsBackground = false
        editorScrollView.borderType = .noBorder
        editorScrollView.hasVerticalScroller = true
        editorScrollView.hasHorizontalScroller = false
        editorScrollView.autohidesScrollers = true
        editorScrollView.scrollerStyle = .overlay
        editorScrollView.automaticallyAdjustsContentInsets = false

        bottomBarView.onSettingsToggle = { [weak self] in
            self?.toggleSettings(nil)
        }

        rootView.addSubview(tabBarView)
        rootView.addSubview(editorScrollView)
        rootView.addSubview(bottomBarView)

        NSLayoutConstraint.activate([
            tabBarView.topAnchor.constraint(equalTo: rootView.topAnchor),
            tabBarView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            tabBarView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),

            editorScrollView.topAnchor.constraint(equalTo: tabBarView.bottomAnchor),
            editorScrollView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            editorScrollView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            editorScrollView.bottomAnchor.constraint(equalTo: bottomBarView.topAnchor),

            bottomBarView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            bottomBarView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            bottomBarView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
        ])
    }

    private func restoreWindowFrame() {
        guard let window else { return }
        if !window.setFrameUsingName(Self.frameAutosaveName) {
            window.center()
        }
        window.setFrameAutosaveName(Self.frameAutosaveName)
    }

    // MARK: - Editor Panes

    private func ensureEditorPane(id: UInt64, index: Int) -> EditorPane {
        if let existing = editorPanes[id] {
            return existing
        }
        let initialWidth = max(
            editorScrollView.contentSize.width,
            window?.contentLayoutRect.width ?? EditorDefaults.defaultWindowWidth
        )
        let pane = EditorPane(tabID: id, content: core.tabContent(at: index), font: editorFont)
        pane.textView.setFrameSize(NSSize(width: initialWidth, height: max(editorScrollView.contentSize.height, 1)))
        pane.onTextChanged = { [weak self] tabID in
            self?.editorTextDidChange(tabID: tabID)
        }
        editorPanes[id] = pane
        return pane
    }

    private func pruneClosedPanes(keeping liveIDs: Set<UInt64>) {
        for id in Array(editorPanes.keys) where !liveIDs.contains(id) {
            editorPanes.removeValue(forKey: id)
            if mountedPaneID == id {
                mountedPaneID = nil
            }
        }
    }

    private func mountActiveEditorPane(focus: Bool) {
        let activeIdx = core.activeIndex
        let activeID = core.tabId(at: activeIdx)
        guard activeID != 0 else { return }

        let pane = ensureEditorPane(id: activeID, index: activeIdx)
        pane.textView.apply(font: editorFont)

        var shouldFocus = focus
        if mountedPaneID != activeID {
            let clipView = editorScrollView.contentView
            if let oldID = mountedPaneID, let oldPane = editorPanes[oldID] {
                oldPane.savedScrollOrigin = clipView.bounds.origin
            }
            let width = max(
                editorScrollView.contentSize.width,
                window?.contentLayoutRect.width ?? EditorDefaults.defaultWindowWidth
            )
            pane.textView.setFrameSize(
                NSSize(width: width, height: max(pane.textView.frame.height, editorScrollView.contentSize.height))
            )
            editorScrollView.documentView = pane.textView
            clipView.scroll(to: pane.savedScrollOrigin ?? .zero)
            editorScrollView.reflectScrolledClipView(clipView)
            mountedPaneID = activeID
            shouldFocus = true
        }

        if shouldFocus {
            window?.makeFirstResponder(pane.textView)
        }
    }

    private func syncUI(focusEditor: Bool) {
        let tabs = core.tabsSnapshot()
        let activeIdx = core.activeIndex
        let activeID = core.tabId(at: activeIdx)

        pruneClosedPanes(keeping: Set(tabs.map(\.id)))
        tabBarView.reload(tabs: tabs, activeID: activeID)
        mountActiveEditorPane(focus: focusEditor)

        if let window {
            let title = core.tabTitle(at: activeIdx)
            if window.title != title {
                window.title = title
            }
        }
    }

    private func editorTextDidChange(tabID: UInt64) {
        guard let pane = editorPanes[tabID] else { return }
        if core.setTabContent(id: tabID, content: pane.text) {
            core.scheduleSave()
        }
    }

    // MARK: - Actions

    @objc func newTab(_ sender: Any?) {
        _ = core.newTab()
        syncUI(focusEditor: true)
        core.scheduleSave()
    }

    @objc func closeTab(_ sender: Any?) {
        closeTab(at: core.activeIndex)
    }

    func selectTab(at index: Int) {
        guard index >= 0, index < core.tabCount else { return }
        if core.selectTab(at: index) {
            syncUI(focusEditor: true)
            core.scheduleSave()
        } else if let mountedPaneID, let pane = editorPanes[mountedPaneID] {
            window?.makeFirstResponder(pane.textView)
        }
    }

    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        let count = core.tabCount
        guard count > 0 else { return }
        let targetIndex: Int
        if sender.tag == 9 {
            targetIndex = count - 1
        } else {
            targetIndex = sender.tag - 1
        }
        guard targetIndex >= 0, targetIndex < count else { return }
        selectTab(at: targetIndex)
    }

    @objc func zoomIn(_ sender: Any?) {
        applyFontSize(core.zoomIn())
    }

    @objc func zoomOut(_ sender: Any?) {
        applyFontSize(core.zoomOut())
    }

    @objc func zoomReset(_ sender: Any?) {
        applyFontSize(core.zoomReset())
    }

    @objc func toggleSettings(_ sender: Any?) {
        settingsPopover.toggle(relativeTo: bottomBarView.settingsAnchorView)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let window, window.isVisible else { return false }
        switch menuItem.action {
        case #selector(zoomIn(_:)):
            return core.fontSize < EditorDefaults.maxFontSize
        case #selector(zoomOut(_:)):
            return core.fontSize > EditorDefaults.minFontSize
        case #selector(zoomReset(_:)):
            return core.fontSize != EditorDefaults.defaultFontSize
        case #selector(selectTabByNumber(_:)):
            if menuItem.tag == 9 { return core.tabCount > 0 }
            return menuItem.tag >= 1 && menuItem.tag <= core.tabCount
        default:
            return true
        }
    }

    private func closeTab(at index: Int) {
        guard index >= 0, index < core.tabCount else { return }
        let closingID = core.tabId(at: index)
        guard core.closeTab(at: index) else { return }
        editorPanes.removeValue(forKey: closingID)
        if mountedPaneID == closingID {
            mountedPaneID = nil
        }
        syncUI(focusEditor: true)
        core.scheduleSave()
    }

    // MARK: - Appearance & Settings

    private func applyTheme() {
        let appearance = Palette.appearance(for: core.theme)
        NSApp.appearance = appearance
        settingsPopover.appearance = appearance
        rootView.needsDisplay = true
    }

    private func applyFontSize(_ size: Int) {
        let font = NSFont.systemFont(ofSize: CGFloat(size))
        if font != editorFont {
            editorFont = font
            if let mountedPaneID {
                editorPanes[mountedPaneID]?.textView.apply(font: font)
            }
        }
        settingsPopover.update(theme: core.theme, fontSize: size)
        core.scheduleSave()
    }

    // MARK: - TabBarViewDelegate

    func tabBarDidSelectTab(id: UInt64) {
        guard let idx = core.index(of: id) else { return }
        selectTab(at: idx)
    }

    func tabBarDidRequestCloseTab(id: UInt64) {
        guard let idx = core.index(of: id) else { return }
        closeTab(at: idx)
    }

    func tabBarDidRequestNewTab() {
        newTab(nil)
    }

    // MARK: - SettingsPopoverDelegate

    func settingsDidSelectTheme(_ theme: ThemePref) {
        core.theme = theme
        applyTheme()
        settingsPopover.update(theme: theme, fontSize: core.fontSize)
        core.scheduleSave()
    }

    func settingsDidSelectFontSize(_ size: Int) {
        let clamped = core.setFontSize(size)
        applyFontSize(clamped)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        settingsPopover.close()
    }
}
