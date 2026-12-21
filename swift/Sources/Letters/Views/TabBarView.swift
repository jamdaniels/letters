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
    func tabBarDidMoveTab(id: UUID, toIndex index: Int)
}

// MARK: - Single Tab

private final class TabItemView: NSView, NSTextFieldDelegate {
    static let height: CGFloat = 26

    private var tab: TabPresentation
    private var isActive: Bool
    private var totalTabCount: Int

    weak var delegate: TabBarViewDelegate?
    /// Strip-level behavior; everything else goes straight to `delegate`.
    var onLayoutChange: (() -> Void)?
    var onDrag: ((NSEvent) -> Void)?
    var onMove: ((Int) -> Void)?

    private let titleField = NSTextField(labelWithString: "")
    private lazy var closeButton: FlatButton = {
        let button = FlatButton(
            symbolName: "xmark",
            pointSize: 9,
            tooltip: "Close Tab (⌘W)",
            diameter: TabItemView.closeButtonSize,
            target: self,
            action: #selector(closeClicked)
        )
        button.isGhost = true
        return button
    }()
    private var renameMinWidth: NSLayoutConstraint!

    private var isHovered = false
    private var isRenaming = false
    private var cancelRename = false

    private static let closeButtonSize: CGFloat = 18
    private static let closeImage = NSImage.centeredSymbol("xmark", pointSize: 9, weight: .semibold, side: closeButtonSize, label: "Close Tab")
    private static let dirtyImage = NSImage.centeredSymbol("circle.fill", pointSize: 6.5, side: closeButtonSize, label: "Unsaved Changes")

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
        layer?.shadowColor = NSColor(white: 0, alpha: 0.06).cgColor
        layer?.shadowRadius = 1.5
        layer?.shadowOffset = CGSize(width: 0, height: -0.5)
        focusRingType = .default
        // `.inVisibleRect` keeps the area in sync with the view, so it never needs replacing.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))

        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilitySubrole(.tabButtonSubrole)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Close Tab") { [weak self] in self?.closeClicked(); return true },
            NSAccessibilityCustomAction(name: "Rename") { [weak self] in self?.beginRename(); return true },
            NSAccessibilityCustomAction(name: "Move Left") { [weak self] in self?.onMove?(-1); return true },
            NSAccessibilityCustomAction(name: "Move Right") { [weak self] in self?.onMove?(1); return true },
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

        addSubview(closeButton)

        renameMinWidth = widthAnchor.constraint(greaterThanOrEqualToConstant: 150)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: TabItemView.height),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 76),
            widthAnchor.constraint(lessThanOrEqualToConstant: 190),

            titleField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleField.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4),

            // Same gap as above and below the button, so it sits concentric in the tab's rounded end.
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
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
        closeButton.setAccessibilityLabel(tab.isDirty ? "Close \(tab.title), unsaved changes" : "Close \(tab.title)")
        refreshVisuals()
        if selectionChanged { NSAccessibility.post(element: self, notification: .valueChanged) }
    }

    // MARK: Inline rename (double-click / context menu)

    private func select() {
        delegate?.tabBarDidSelectTab(id: tab.id)
    }

    func beginRename() {
        guard !isRenaming, let window else { return }
        select()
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
            if commit { self.delegate?.tabBarDidRenameTab(id: self.tab.id, newTitle: newTitle) }
            self.delegate?.tabBarDidEndRenaming()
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
            select()
            onDrag?(event)
        }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2, bounds.contains(convert(event.locationInWindow, from: nil)) {
            closeClicked()
            return
        }
        super.otherMouseUp(with: event)
    }

    @objc private func closeClicked() {
        delegate?.tabBarDidRequestCloseTab(id: tab.id)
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
        case .carriageReturn?, .enter?: select()
        default:
            if event.charactersIgnoringModifiers == " " { select() } else { super.keyDown(with: event) }
        }
    }

    private func focusSibling(offset: Int) {
        guard let tabs = (superview as? NSStackView)?.arrangedSubviews,
              let index = tabs.firstIndex(of: self), tabs.indices.contains(index + offset) else { return }
        window?.makeFirstResponder(tabs[index + offset])
    }

    override func accessibilityPerformPress() -> Bool {
        select()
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
    @objc private func menuSave() { delegate?.tabBarDidRequestSaveTab(id: tab.id) }
    @objc private func menuReveal() { delegate?.tabBarDidRequestRevealInFinder(id: tab.id) }
    @objc private func menuCloseOthers() { delegate?.tabBarDidRequestCloseOtherTabs(keepingID: tab.id) }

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

        let foreground = isActive ? Palette.text : Palette.textSecondary
        titleField.textColor = foreground
        closeButton.contentTintColor = foreground

        // The close button shows on the active/hovered tab; a dirty disk-backed tab shows a dot instead
        // until hovered (same convention as Xcode / VS Code).
        if isRenaming {
            closeButton.isHidden = true
        } else if tab.isDirty && !isHovered {
            closeButton.isHidden = false
            closeButton.image = TabItemView.dirtyImage
        } else {
            closeButton.isHidden = !(isActive || isHovered)
            closeButton.image = TabItemView.closeImage
        }
    }
}

// MARK: - Horizontal scroll view (vertical wheel scrolls tabs sideways)

private final class TabScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard let docView = documentView else { return super.scrollWheel(with: event) }
        let maxX = max(0, docView.frame.width - contentView.bounds.width)
        guard maxX > 0 else { return }
        var delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        // Mouse wheels report lines, not points (trackpads are precise); scale like NSScrollView does.
        if !event.hasPreciseScrollingDeltas { delta *= horizontalLineScroll }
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

    weak var delegate: TabBarViewDelegate? {
        didSet { tabViews.values.forEach { $0.delegate = delegate } }
    }

    private let scrollView = TabScrollView()
    private let stackView = NSStackView()
    private var tabViews: [UUID: TabItemView] = [:]
    private var orderedIDs: [UUID] = []
    private var activeID: UUID?
    private var widthConstraint: NSLayoutConstraint!
    /// Set while a tab is lifted out of the strip: puts it back and ends the drag.
    private var cancelReorder: (() -> Void)?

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
        // Tabs scrolled past an edge are cut by the track's (concentric) curve rather than a straight line.
        layer?.masksToBounds = true

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.wantsLayer = true
        scrollView.layer?.mask = edgeFade
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.verticalScrollElasticity = .none
        scrollView.horizontalLineScroll = 40
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentView.drawsBackground = false
        scrollView.setAccessibilityElement(false)

        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = 2
        stackView.edgeInsets = NSEdgeInsets(top: 0, left: TabBarView.inset, bottom: 0, right: TabBarView.inset)
        scrollView.documentView = stackView
        addSubview(scrollView)

        scrollView.contentView.postsBoundsChangedNotifications = true
        stackView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateEdgeFade), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(updateEdgeFade), name: NSView.frameDidChangeNotification, object: stackView)

        widthConstraint = widthAnchor.constraint(equalToConstant: 100)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: TabBarView.height),
            widthConstraint,

            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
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

    override func layout() {
        super.layout()
        updateEdgeFade()
    }

    // MARK: Edge fade (hints that the strip scrolls)

    private static let fadeWidth: CGFloat = 24
    private let edgeFade: CAGradientLayer = {
        let layer = CAGradientLayer()
        layer.startPoint = CGPoint(x: 0, y: 0.5)
        layer.endPoint = CGPoint(x: 1, y: 0.5)
        return layer
    }()

    /// Fades a side only while there is more to scroll in that direction.
    @objc private func updateEdgeFade() {
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        let offset = scrollView.contentView.bounds.minX
        let maxOffset = stackView.frame.width - scrollView.contentView.bounds.width
        let fadeLeft = offset > 0.5
        let fadeRight = offset < maxOffset - 0.5
        let fraction = min(0.5, TabBarView.fadeWidth / width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeFade.frame = scrollView.layer?.bounds ?? scrollView.bounds
        let opaque = NSColor.black.cgColor
        edgeFade.colors = [fadeLeft ? NSColor.clear.cgColor : opaque, opaque, opaque, fadeRight ? NSColor.clear.cgColor : opaque]
        edgeFade.locations = [0, NSNumber(value: fraction), NSNumber(value: 1 - fraction), 1]
        CATransaction.commit()
    }

    func reload(tabs: [TabPresentation], activeID: UUID) {
        let newIDs = tabs.map(\.id)
        var inserted: [TabItemView] = []
        var removed: [TabItemView] = []
        // Opening and closing tabs animate; the first fill and drag reorders (already in place) don't.
        let animate = newIDs != orderedIDs && !orderedIDs.isEmpty && window?.isVisible == true
        if newIDs != orderedIDs {
            cancelReorder?()
            // Touch only what changed: re-adding a tab view makes it skip a frame.
            let remaining = Set(newIDs)
            removed = orderedIDs.filter { !remaining.contains($0) }.compactMap { tabViews[$0] }
            removed.forEach(stackView.removeArrangedSubview)
            let kept = newIDs.compactMap { tabViews[$0] }
            if kept != stackView.arrangedSubviews {
                stackView.arrangedSubviews.forEach(stackView.removeArrangedSubview)
                kept.forEach(stackView.addArrangedSubview)
            }
            var next: [UUID: TabItemView] = [:]
            for (index, tab) in tabs.enumerated() {
                if let view = tabViews[tab.id] {
                    next[tab.id] = view
                } else {
                    let view = makeTabItemView(tab: tab, isActive: tab.id == activeID, totalTabCount: tabs.count)
                    stackView.insertArrangedSubview(view, at: index)
                    inserted.append(view)
                    next[tab.id] = view
                }
            }
            tabViews = next
            orderedIDs = newIDs
            setAccessibilityTabs(stackView.arrangedSubviews)
            if !animate { removed.forEach { $0.removeFromSuperview() } }
        }
        for tab in tabs {
            tabViews[tab.id]?.configure(tab: tab, isActive: tab.id == activeID, totalTabCount: tabs.count)
        }
        if animate {
            animateStripChange(inserted: inserted, removed: removed)
        } else {
            updateWidth()
        }
        if self.activeID != activeID {
            self.activeID = activeID
            scrollTabIntoView(id: activeID)
        }
    }

    private var fittingWidth: CGFloat {
        let content = stackView.fittingSize.width
        return max(90, min(content, availableWidth)).rounded()
    }

    private func updateWidth() {
        let width = fittingWidth
        if widthConstraint.constant != width {
            widthConstraint.constant = width
        }
    }

    // MARK: Open / close animation

    /// Strong ease-out for fades.
    private static let easeOut = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    /// Drawer-style curve for movement: responsive, but spread over enough frames to read as motion.
    private static let slide = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)

    /// Neighbors (and, through the strip's width, the `+` button) slide to make room or close the gap. New tabs
    /// fade in at their place; closed tabs stay where they were, behind their neighbors, and fade out a bit faster.
    /// With Reduce Motion only the fades remain.
    private func animateStripChange(inserted: [TabItemView], removed: [TabItemView]) {
        let moveDuration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.25

        for view in removed {
            let frame = view.frame
            view.delegate = nil
            view.translatesAutoresizingMaskIntoConstraints = true
            view.autoresizingMask = [.maxXMargin, .minYMargin]  // pins only its own frame, not the stack's size
            view.frame = frame
            stackView.addSubview(view, positioned: .below, relativeTo: nil)
        }

        // Start new tabs at (about) their final frame, so they fade in place instead of growing from a corner.
        let arranged = stackView.arrangedSubviews
        for view in inserted {
            guard let index = arranged.firstIndex(of: view) else { continue }
            let x = index == 0 ? stackView.edgeInsets.left : arranged[index - 1].frame.maxX + stackView.spacing
            let size = view.fittingSize
            view.frame = NSRect(x: x, y: ((stackView.bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            view.alphaValue = 0
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = moveDuration
            context.timingFunction = Self.slide
            context.allowsImplicitAnimation = true
            stackView.layoutSubtreeIfNeeded()
            widthConstraint.animator().constant = fittingWidth
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = Self.easeOut
            inserted.forEach { $0.animator().alphaValue = 1 }
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            context.timingFunction = Self.easeOut
            removed.forEach { $0.animator().alphaValue = 0 }
        } completionHandler: {
            MainActor.assumeIsolated { removed.forEach { $0.removeFromSuperview() } }
        }
    }

    /// Updates a single tab (e.g. its dirty state) without touching the rest of the strip.
    func update(tab: TabPresentation) {
        tabViews[tab.id]?.configure(tab: tab, isActive: tab.id == activeID, totalTabCount: orderedIDs.count)
    }

    func beginRenaming(tabID: UUID) {
        tabViews[tabID]?.beginRename()
    }

    private func makeTabItemView(tab: TabPresentation, isActive: Bool, totalTabCount: Int) -> TabItemView {
        let view = TabItemView(tab: tab, isActive: isActive, totalTabCount: totalTabCount)
        let id = tab.id
        view.delegate = delegate
        view.onLayoutChange = { [weak self] in self?.updateWidth() }
        view.onDrag = { [weak self, weak view] event in
            guard let self, let view else { return }
            self.trackReorderDrag(of: view, id: id, mouseDown: event)
        }
        view.onMove = { [weak self] offset in
            guard let self, let index = self.orderedIDs.firstIndex(of: id) else { return }
            let target = index + offset
            guard self.orderedIDs.indices.contains(target) else { return }
            self.delegate?.tabBarDidMoveTab(id: id, toIndex: target)
        }
        return view
    }

    // MARK: Drag to reorder

    /// Runs a mouse-tracking loop after a tab is pressed. Once the pointer moves past a small threshold the tab
    /// lifts out of the strip and follows the pointer while its neighbors slide aside; on release the move is
    /// committed and the tab settles into the gap. Tabs opening or closing meanwhile (e.g. a finished file read)
    /// end the drag.
    private func trackReorderDrag(of tabView: TabItemView, id: UUID, mouseDown: NSEvent) {
        guard let window, orderedIDs.count > 1,
              let fromIndex = stackView.arrangedSubviews.firstIndex(of: tabView) else { return }

        let startX = stackView.convert(mouseDown.locationInWindow, from: nil).x
        let placeholder = NSView()
        var startFrame = NSRect.zero
        var grabOffset: CGFloat = 0
        var targetIndex = fromIndex
        var isDragging = false
        var isCancelled = false

        /// Puts the tab view into the strip at `index`, replacing the placeholder.
        func drop(at index: Int) {
            cancelReorder = nil
            stackView.removeArrangedSubview(placeholder)
            placeholder.removeFromSuperview()
            tabView.translatesAutoresizingMaskIntoConstraints = false
            stackView.insertArrangedSubview(tabView, at: index)
        }

        func lift() {
            isDragging = true
            cancelReorder = {
                isCancelled = true
                drop(at: fromIndex)
            }
            layoutSubtreeIfNeeded()
            startFrame = tabView.frame
            grabOffset = startX - startFrame.minX
            placeholder.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                placeholder.widthAnchor.constraint(equalToConstant: startFrame.width),
                placeholder.heightAnchor.constraint(equalToConstant: startFrame.height),
            ])
            stackView.removeArrangedSubview(tabView)  // stays a subview, now positioned by frame
            stackView.insertArrangedSubview(placeholder, at: fromIndex)
            tabView.translatesAutoresizingMaskIntoConstraints = true
            tabView.frame = startFrame
            stackView.addSubview(tabView, positioned: .above, relativeTo: nil)
            stackView.layoutSubtreeIfNeeded()
        }

        func follow(_ event: NSEvent) {
            _ = stackView.autoscroll(with: event)
            let x = stackView.convert(event.locationInWindow, from: nil).x
            let minX = stackView.edgeInsets.left
            let maxX = max(minX, stackView.bounds.width - stackView.edgeInsets.right - startFrame.width)
            tabView.setFrameOrigin(NSPoint(x: min(max(minX, x - grabOffset), maxX), y: startFrame.minY))

            // A neighbor gives way once the dragged tab's edge passes its center. (Comparing centers would keep a tab
            // from reaching the ends of the strip past a tab of a different width.)
            let others = stackView.arrangedSubviews.filter { $0 !== placeholder }
            let newIndex = others.enumerated().count { index, other in
                other.frame.midX < (index < targetIndex ? tabView.frame.minX : tabView.frame.maxX)
            }
            guard newIndex != targetIndex else { return }
            targetIndex = newIndex
            stackView.removeArrangedSubview(placeholder)
            stackView.insertArrangedSubview(placeholder, at: newIndex)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                context.allowsImplicitAnimation = true
                stackView.layoutSubtreeIfNeeded()
            }
        }

        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking) { event, stop in
            guard let event else { return }
            if event.type == .leftMouseUp || isCancelled {
                stop.pointee = true
                return
            }
            if !isDragging {
                let x = stackView.convert(event.locationInWindow, from: nil).x
                guard abs(x - startX) >= 4 else { return }
                lift()
            }
            follow(event)
        }
        guard isDragging, !isCancelled else { return }

        // Commit before animating, so nothing that happens during the animation can see a half-finished move.
        let releasedFrame = tabView.frame
        drop(at: targetIndex)
        if targetIndex != fromIndex {
            orderedIDs.remove(at: fromIndex)
            orderedIDs.insert(id, at: targetIndex)
            setAccessibilityTabs(stackView.arrangedSubviews)
            delegate?.tabBarDidMoveTab(id: id, toIndex: targetIndex)
        }
        stackView.layoutSubtreeIfNeeded()
        let settledFrame = tabView.frame
        tabView.frame = releasedFrame
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            tabView.animator().frame = settledFrame
        }
    }

    private func scrollTabIntoView(id: UUID) {
        DispatchQueue.main.async { [weak self] in
            // When every tab fits there is nothing to scroll; the strip may still be growing towards its width.
            guard let self, let target = self.tabViews[id],
                  self.stackView.fittingSize.width > self.availableWidth else { return }
            self.layoutSubtreeIfNeeded()
            target.scrollToVisible(target.bounds.insetBy(dx: -TabBarView.fadeWidth, dy: 0))
        }
    }
}
