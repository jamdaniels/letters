import Cocoa

/// Everything the tab strip needs to draw a tab; deliberately excludes document contents.
struct TabPresentation {
    let id: UUID
    let title: String
    let filePath: String?
    let isDirty: Bool
}

@MainActor
protocol TabBarViewDelegate: AnyObject {
    func tabBarDidSelectTab(id: UUID)
    func tabBarDidRequestCloseTab(id: UUID)
    func tabBarDidRequestCloseOtherTabs(keepingID: UUID)
    func tabBarDidRenameTab(id: UUID, newTitle: String)
    func tabBarDidEndRenaming()
    func tabBarDidRequestSaveTab(id: UUID)
    func tabBarDidRequestRevealInFinder(id: UUID)
}

// MARK: - Single Tab

private final class TabItemView: NSView, NSTextFieldDelegate {
    static let height: CGFloat = 26

    private var tab: TabPresentation
    private var isActive: Bool
    private var totalTabCount: Int

    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    var onCloseOthers: (() -> Void)?
    var onRename: ((String) -> Void)?
    var onRenameEnded: (() -> Void)?
    var onSave: (() -> Void)?
    var onRevealInFinder: (() -> Void)?
    var onLayoutChange: (() -> Void)?

    private let titleField = NSTextField(labelWithString: "")
    private let closeButton = NSButton(frame: .zero)
    private var renameMinWidth: NSLayoutConstraint!

    private var isHovered = false
    private var isRenaming = false
    private var cancelRename = false
    private var trackingArea: NSTrackingArea?

    private static let closeImage = NSImage.symbol("xmark", pointSize: 9, weight: .semibold, label: "Close Tab")
    private static let dirtyImage = NSImage.symbol("circle.fill", pointSize: 6.5, weight: .regular, label: "Unsaved Changes")

    init(tab: TabPresentation, isActive: Bool, totalTabCount: Int) {
        self.tab = tab
        self.isActive = isActive
        self.totalTabCount = totalTabCount
        super.init(frame: .zero)
        setupViews()
        configure(tab: tab, isActive: isActive, totalTabCount: totalTabCount)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = TabItemView.height / 2
        layer?.cornerCurve = .continuous
        focusRingType = .default

        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilitySubrole(.tabButtonSubrole)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Close Tab") { [weak self] in self?.onClose?(); return true },
            NSAccessibilityCustomAction(name: "Rename") { [weak self] in self?.beginRename(); return true },
        ])

        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleField.lineBreakMode = .byTruncatingTail
        titleField.usesSingleLineMode = true
        titleField.cell?.isScrollable = false
        titleField.focusRingType = .none
        titleField.cell?.setAccessibilityElement(false)
        titleField.delegate = self
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(titleField)

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.bezelStyle = .accessoryBarAction
        closeButton.isBordered = true
        closeButton.showsBorderOnlyWhileMouseInside = true
        closeButton.imagePosition = .imageOnly
        closeButton.toolTip = "Close Tab (⌘W)"
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        addSubview(closeButton)

        renameMinWidth = widthAnchor.constraint(greaterThanOrEqualToConstant: 150)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: TabItemView.height),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 76),
            widthAnchor.constraint(lessThanOrEqualToConstant: 190),

            titleField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleField.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -2),

            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 18),
            closeButton.heightAnchor.constraint(equalToConstant: 18),
        ])
    }

    func configure(tab: TabPresentation, isActive: Bool, totalTabCount: Int) {
        let selectionChanged = isActive != self.isActive
        self.tab = tab
        self.isActive = isActive
        self.totalTabCount = totalTabCount
        if !isRenaming, titleField.stringValue != tab.title {
            titleField.stringValue = tab.title
        }
        toolTip = tab.filePath ?? tab.title
        setAccessibilityLabel(tab.title)
        setAccessibilityHelp(tab.filePath)
        setAccessibilityValue(NSNumber(value: isActive))
        setAccessibilitySelected(isActive)
        closeButton.setAccessibilityLabel(isDirty ? "Close \(tab.title), unsaved changes" : "Close \(tab.title)")
        refreshVisuals()
        if selectionChanged { NSAccessibility.post(element: self, notification: .valueChanged) }
    }

    /// The dot replaces the close icon for disk-backed tabs with unsaved changes.
    private var isDirty: Bool { tab.filePath != nil && tab.isDirty }

    // MARK: Inline rename (double-click / context menu)

    func beginRename() {
        guard !isRenaming, let window else { return }
        onSelect?()
        isRenaming = true
        cancelRename = false
        titleField.isEditable = true
        titleField.isSelectable = true
        titleField.cell?.isScrollable = true
        titleField.cell?.setAccessibilityElement(true)
        renameMinWidth.isActive = true
        onLayoutChange?()
        refreshVisuals()
        if window.makeFirstResponder(titleField) {
            titleField.currentEditor()?.selectAll(nil)
        } else {
            finishRename()
        }
    }

    private func finishRename() {
        guard isRenaming else { return }
        isRenaming = false
        let newTitle = titleField.stringValue
        let commit = !cancelRename
        titleField.isEditable = false
        titleField.isSelectable = false
        titleField.cell?.isScrollable = false
        titleField.cell?.setAccessibilityElement(false)
        titleField.stringValue = tab.title
        renameMinWidth.isActive = false
        onLayoutChange?()
        refreshVisuals()
        // Defer model updates until AppKit has finished tearing down the field editor.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if commit { self.onRename?(newTitle) }
            self.onRenameEnded?()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            window?.makeFirstResponder(nil)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancelRename = true
            window?.makeFirstResponder(nil)
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        finishRename()
    }

    // MARK: Mouse

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === closeButton || isRenaming { return hit }
        return self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshVisuals()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshVisuals()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            beginRename()
        } else if event.clickCount == 1 {
            onSelect?()
        }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2, bounds.contains(convert(event.locationInWindow, from: nil)) {
            onClose?()
            return
        }
        super.otherMouseUp(with: event)
    }

    @objc private func closeClicked() {
        onClose?()
    }

    // MARK: Keyboard (Full Keyboard Access) & accessibility

    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: TabItemView.height / 2, yRadius: TabItemView.height / 2).fill()
    }

    override func becomeFirstResponder() -> Bool {
        scrollToVisible(bounds)
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow?: focusSibling(offset: -1)
        case .rightArrow?: focusSibling(offset: 1)
        case .carriageReturn?, .enter?: onSelect?()
        default:
            if event.charactersIgnoringModifiers == " " { onSelect?() } else { super.keyDown(with: event) }
        }
    }

    private func focusSibling(offset: Int) {
        guard let tabs = (superview as? NSStackView)?.arrangedSubviews,
              let index = tabs.firstIndex(of: self), tabs.indices.contains(index + offset) else { return }
        window?.makeFirstResponder(tabs[index + offset])
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        contextMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height), in: self)
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu() }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        menu.autoenablesItems = false
        add("Rename", #selector(menuRename))
        add("Save", #selector(menuSave))
        add("Reveal in Finder", #selector(menuReveal), enabled: tab.filePath != nil)
        menu.addItem(.separator())
        add("Close Tab", #selector(closeClicked))
        add("Close Other Tabs", #selector(menuCloseOthers), enabled: totalTabCount > 1)
        return menu
    }

    @objc private func menuRename() { beginRename() }
    @objc private func menuSave() { onSave?() }
    @objc private func menuReveal() { onRevealInFinder?() }
    @objc private func menuCloseOthers() { onCloseOthers?() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshVisuals()
    }

    func refreshVisuals() {
        let raised = isActive || isRenaming
        let bg: NSColor = raised ? Palette.tabRaised : (isHovered ? Palette.tabHover : .clear)
        layer?.backgroundColor = Palette.cgColor(bg, for: effectiveAppearance)
        if isRenaming {
            layer?.borderWidth = 1.5
            layer?.borderColor = Palette.cgColor(Palette.accent, for: effectiveAppearance)
        } else {
            layer?.borderWidth = raised ? 0.5 : 0
            layer?.borderColor = raised ? Palette.cgColor(Palette.tabRaisedBorder, for: effectiveAppearance) : nil
        }
        layer?.shadowOpacity = raised ? 1 : 0
        layer?.shadowColor = NSColor(white: 0, alpha: 0.06).cgColor
        layer?.shadowRadius = 1.5
        layer?.shadowOffset = CGSize(width: 0, height: -0.5)

        titleField.textColor = isActive ? Palette.text : Palette.textSecondary

        // The close button shows on the active/hovered tab; a dirty disk-backed tab shows a dot instead
        // until hovered (same convention as Xcode / VS Code).
        if isRenaming {
            closeButton.isHidden = true
        } else if isDirty && !isHovered {
            closeButton.isHidden = false
            closeButton.image = TabItemView.dirtyImage
            closeButton.contentTintColor = Palette.textSecondary
        } else {
            closeButton.isHidden = !(isActive || isHovered)
            closeButton.image = TabItemView.closeImage
            closeButton.contentTintColor = Palette.textSecondary
        }
    }
}

// MARK: - Horizontal scroll view (vertical wheel scrolls tabs sideways)

private final class TabScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard let docView = documentView else { return super.scrollWheel(with: event) }
        let maxX = max(0, docView.frame.width - contentView.bounds.width)
        guard maxX > 0 else { return }
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        var origin = contentView.bounds.origin
        origin.x = min(max(0, origin.x - delta), maxX)
        contentView.scroll(to: origin)
        reflectScrolledClipView(contentView)
    }
}

// MARK: - Tab Strip (hosted in a borderless toolbar item; draws its own flat track)

final class TabBarView: NSView {
    static let height: CGFloat = 32
    /// Equals the tabs' vertical gap ((height - tab height) / 2), so their corners stay concentric with the track.
    private static let inset: CGFloat = 3

    weak var delegate: TabBarViewDelegate?

    private let scrollView = TabScrollView()
    private let stackView = NSStackView()
    private var tabViews: [UUID: TabItemView] = [:]
    private var orderedIDs: [UUID] = []
    private var activeID: UUID?
    private var widthConstraint: NSLayoutConstraint!

    // The toolbar is outside the content view, so pass Escape on to it; NSWindow would swallow it.
    override func cancelOperation(_ sender: Any?) {
        window?.contentView?.cancelOperation(sender)
    }

    /// Width the toolbar can give the strip. The strip hugs its tabs up to this and scrolls beyond it
    /// (a toolbar would otherwise move the whole item into its overflow menu).
    var availableWidth: CGFloat = 600 {
        didSet { if availableWidth != oldValue { updateWidth() } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Tabs")
        wantsLayer = true
        layer?.cornerRadius = TabBarView.height / 2
        layer?.cornerCurve = .continuous

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.verticalScrollElasticity = .none
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentView.drawsBackground = false
        scrollView.setAccessibilityElement(false)

        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = 2
        scrollView.documentView = stackView
        addSubview(scrollView)

        let inset = TabBarView.inset
        widthConstraint = widthAnchor.constraint(equalToConstant: 100)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: TabBarView.height),
            widthConstraint,

            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            stackView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            stackView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentView.bottomAnchor),
        ])
    }

    override func updateLayer() {
        layer?.backgroundColor = Palette.cgColor(Palette.tabTrack, for: effectiveAppearance)
    }

    override var wantsUpdateLayer: Bool { true }

    func reload(tabs: [TabPresentation], activeID: UUID) {
        let newIDs = tabs.map(\.id)
        if newIDs != orderedIDs {
            for view in stackView.arrangedSubviews {
                stackView.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            var next: [UUID: TabItemView] = [:]
            for tab in tabs {
                let view = tabViews[tab.id] ?? makeTabItemView(tab: tab, isActive: tab.id == activeID, totalTabCount: tabs.count)
                next[tab.id] = view
                stackView.addArrangedSubview(view)
            }
            tabViews = next
            orderedIDs = newIDs
            setAccessibilityTabs(stackView.arrangedSubviews)
        }
        for tab in tabs {
            tabViews[tab.id]?.configure(tab: tab, isActive: tab.id == activeID, totalTabCount: tabs.count)
        }
        updateWidth()
        if self.activeID != activeID {
            self.activeID = activeID
            scrollTabIntoView(id: activeID)
        }
    }

    private func updateWidth() {
        let content = stackView.fittingSize.width + TabBarView.inset * 2
        let width = max(90, min(content, availableWidth)).rounded()
        if widthConstraint.constant != width {
            widthConstraint.constant = width
        }
    }

    /// Updates a single tab (e.g. its dirty state) without touching the rest of the strip.
    func update(tab: TabPresentation, activeID: UUID) {
        tabViews[tab.id]?.configure(tab: tab, isActive: tab.id == activeID, totalTabCount: orderedIDs.count)
    }

    func beginRenaming(tabID: UUID) {
        tabViews[tabID]?.beginRename()
    }

    private func makeTabItemView(tab: TabPresentation, isActive: Bool, totalTabCount: Int) -> TabItemView {
        let view = TabItemView(tab: tab, isActive: isActive, totalTabCount: totalTabCount)
        let id = tab.id
        view.onSelect = { [weak self] in self?.delegate?.tabBarDidSelectTab(id: id) }
        view.onClose = { [weak self] in self?.delegate?.tabBarDidRequestCloseTab(id: id) }
        view.onCloseOthers = { [weak self] in self?.delegate?.tabBarDidRequestCloseOtherTabs(keepingID: id) }
        view.onRename = { [weak self] title in self?.delegate?.tabBarDidRenameTab(id: id, newTitle: title) }
        view.onRenameEnded = { [weak self] in self?.delegate?.tabBarDidEndRenaming() }
        view.onSave = { [weak self] in self?.delegate?.tabBarDidRequestSaveTab(id: id) }
        view.onRevealInFinder = { [weak self] in self?.delegate?.tabBarDidRequestRevealInFinder(id: id) }
        view.onLayoutChange = { [weak self] in self?.updateWidth() }
        return view
    }

    private func scrollTabIntoView(id: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let target = self.tabViews[id] else { return }
            self.layoutSubtreeIfNeeded()
            target.scrollToVisible(target.bounds.insetBy(dx: -6, dy: 0))
        }
    }
}
