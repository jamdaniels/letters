import Cocoa
import LettersCore

@MainActor
protocol SidebarDelegate: AnyObject {
    /// A single click previews a file, a double click keeps its tab.
    func sidebarDidOpenFile(_ url: URL, preview: Bool)
    func sidebarDidRequestOpenFolder()
    func sidebarDidRequestSettings()
    func sidebarDidRequestRename(_ url: URL, isDirectory: Bool)
    func sidebarDidRequestMoveToTrash(_ urls: [URL])
    func sidebarDidSelectSort(_ sort: SidebarSort)
}

/// The folder of the window as a tree: the folder's name, then its contents, all collapsed at first.
final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    weak var delegate: SidebarDelegate?

    /// Space between the glass and the buttons on it.
    private static let buttonInset: CGFloat = 2

    private let root: FileNode?
    private var watcher: FileWatcher?
    private let outlineView = FileOutlineView()
    private let scrollView = EditorScrollView()
    private lazy var settingsButton = makeButton("gearshape", tooltip: "Settings (⌘,)", action: #selector(openSettings))
    private lazy var sortButton = makeButton("arrow.up.arrow.down", tooltip: "Sort Files", action: #selector(showSortMenu))
    /// File of the active tab, selected while it is visible in the tree.
    private var activeFile: URL?
    var sort: SidebarSort {
        didSet { if sort != oldValue { sortFiles() } }
    }
    /// Waits for a calm moment to sort the files by their new dates.
    private var pendingSort: Task<Void, Never>?

    init(folder: URL?, sort: SidebarSort) {
        self.sort = sort
        root = folder.map { FileNode(url: $0, sort: sort) }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = SidebarView(outlineView: outlineView)
        if let root {
            setupTree()
            watcher = FileWatcher(paths: [FileIdentity.key(for: root.url)]) { [weak self] in
                self?.refresh()
                self?.sortWhenCalm()
            }
        } else {
            setupEmptyState()
        }
        setupButtons()
    }

    /// On glass over the end of the tree. Without a folder there is nothing to sort.
    private func setupButtons() {
        var views: [NSView] = [settingsButton]
        if root != nil {
            let divider = NSBox(fill: Palette.hairline)
            views += [divider, sortButton]
            NSLayoutConstraint.activate([
                divider.widthAnchor.constraint(equalToConstant: 1),
                divider.heightAnchor.constraint(equalToConstant: 16),
            ])
        }
        let glass = GlassPill()
        glass.setViews(views, spacing: 3, inset: Self.buttonInset)
        view.addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: GlassButton.margin),
            glass.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -GlassButton.margin),
        ])
    }

    private func makeButton(_ symbolName: String, tooltip: String, action: Selector) -> FlatButton {
        let diameter = GlassButton.height - Self.buttonInset * 2
        let button = FlatButton(symbolName: symbolName, pointSize: 13, tooltip: tooltip, diameter: diameter, target: self, action: action)
        button.style = .ghost
        button.contentTintColor = Palette.text
        return button
    }

    private func setupEmptyState() {
        let button = FlatButton(title: "Open Folder…", height: 28, tooltip: "Open a Folder in a New Window", target: self, action: #selector(openFolder))
        view.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            button.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    @objc private func openFolder() {
        delegate?.sidebarDidRequestOpenFolder()
    }

    @objc private func openSettings() {
        delegate?.sidebarDidRequestSettings()
    }

    @objc private func showSortMenu() {
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: "Sort By"))
        for sort in SidebarSort.allCases {
            let item = menu.add(sort.label, #selector(selectSort(_:)), target: self)
            item.representedObject = sort
            item.state = sort == self.sort ? .on : .off
        }
        // Above the button, which is flipped.
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -menu.size.height - 6), in: sortButton)
    }

    @objc private func selectSort(_ sender: NSMenuItem) {
        guard let sort = sender.representedObject as? SidebarSort else { return }
        delegate?.sidebarDidSelectSort(sort)
    }

    private func setupTree() {
        let column = NSTableColumn(identifier: .init("name"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .fullWidth
        outlineView.backgroundColor = .clear
        outlineView.rowHeight = 27
        outlineView.intercellSpacing = NSSize(width: 0, height: FileOutlineView.rowGap)
        outlineView.autoresizesOutlineColumn = false
        outlineView.indentationPerLevel = 16
        outlineView.focusRingType = .none
        outlineView.allowsMultipleSelection = true
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(rowClicked)
        outlineView.doubleAction = #selector(rowDoubleClicked)
        outlineView.onOpen = { [weak self] in self?.openSelectedRow() }
        outlineView.setAccessibilityLabel("Files")
        outlineView.menuForRows = { [weak self] rows in self?.menu(forRows: rows) }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.contentInsets.bottom = GlassButton.clearance
        scrollView.documentView = outlineView
        view.addSubview(scrollView)
        NSLayoutConstraint.activate(scrollView.pinEdges(to: view))
        outlineView.reloadData()
    }

    // MARK: - Content

    /// Files stay in their places when they are edited, until they are sorted again.
    func refresh() {
        guard let root else { return }
        reload(root.refresh())
    }

    private func sortFiles() {
        guard let root else { return }
        reload(root.sort(by: sort))
    }

    private func reload(_ changed: [FileNode]) {
        guard isViewLoaded, !changed.isEmpty else { return }
        let selected = selectedNodes
        for node in changed {
            if node === root { outlineView.reloadData() } else { outlineView.reloadItem(node, reloadChildren: true) }
        }
        let rows = IndexSet(selected.map(outlineView.row(forItem:)).filter { $0 >= 0 })
        if rows.isEmpty { selectActiveFile() } else { outlineView.selectRowIndexes(rows, byExtendingSelection: false) }
    }

    /// Files don't move while someone types, uses the mouse or has selected several.
    private func sortWhenCalm() {
        guard sort == .lastEdited, pendingSort == nil else { return }
        pendingSort = Task { [weak self] in
            var idle: TimeInterval = 0
            while true {
                try? await Task.sleep(for: .seconds(max(1, 3 - idle)))
                guard let self else { return }
                idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
                guard idle >= 3, outlineView.numberOfSelectedRows < 2 else { continue }
                pendingSort = nil
                return sortFiles()
            }
        }
    }

    /// A renamed folder is a new one to the tree, so what was open in it is opened again.
    func itemWasRenamed(_ item: URL, to name: String) {
        guard let root, isViewLoaded else { return }
        let expanded = (0..<outlineView.numberOfRows).compactMap(node(atRow:))
            .filter { outlineView.isItemExpanded($0) }
            .compactMap { FileIdentity.url($0.url, afterRenaming: item, to: name) }
        refresh()
        for url in expanded { root.loadedNode(for: url).map { outlineView.expandItem($0) } }
    }

    /// Marks the file of the active tab. Folders stay as they are: a collapsed one isn't opened for it.
    func setActiveFile(_ url: URL?) {
        guard url != activeFile else { return }
        activeFile = url
        selectActiveFile()
        if outlineView.selectedRow >= 0 { outlineView.scrollRowToVisible(outlineView.selectedRow) }
    }

    /// Doesn't scroll: opening or closing a folder must leave the tree where it is.
    private func selectActiveFile() {
        guard let root, isViewLoaded else { return }
        let row = activeFile.flatMap(root.loadedNode(for:)).map(outlineView.row(forItem:)) ?? -1
        // Not `deselectAll`, which `selectionShouldChange` stops during a click.
        outlineView.selectRowIndexes(row < 0 ? [] : [row], byExtendingSelection: false)
    }

    // MARK: - Actions

    private func node(atRow row: Int) -> FileNode? {
        row < 0 ? nil : outlineView.item(atRow: row) as? FileNode
    }

    private var selectedNodes: [FileNode] { outlineView.selectedRowIndexes.compactMap(node(atRow:)) }

    @objc private func rowClicked() {
        guard !outlineView.isSelectingClick, let node = node(atRow: outlineView.clickedRow) else { return }
        if node !== root { open(node, preview: true) }
        // The keyboard may have left the selection on another row, or several are selected.
        if node.isDirectory || !node.isOpenable {
            selectActiveFile()
        } else {
            outlineView.selectRowIndexes([outlineView.clickedRow], byExtendingSelection: false)
        }
    }

    @objc private func rowDoubleClicked() {
        guard !outlineView.isSelectingClick, let node = node(atRow: outlineView.clickedRow), node !== root else { return }
        // Two quick clicks open a folder and close it again.
        guard !node.isDirectory else { return rowClicked() }
        if node.isOpenable { open(node, preview: false) } else { NSWorkspace.shared.open(node.url) }
    }

    private func openSelectedRow() {
        guard outlineView.numberOfSelectedRows == 1, let node = node(atRow: outlineView.selectedRow) else { return }
        open(node, preview: false)
    }

    private func open(_ node: FileNode, preview: Bool) {
        if node.isDirectory {
            if outlineView.isItemExpanded(node) {
                outlineView.animator().collapseItem(node)
            } else {
                outlineView.animator().expandItem(node)
            }
        } else if node.isOpenable {
            delegate?.sidebarDidOpenFile(node.url, preview: preview)
        }
    }

    private func menu(forRows rows: IndexSet) -> NSMenu {
        let nodes = rows.compactMap(node(atRow:))
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            menu.add(title, action, target: self).representedObject = nodes
        }
        add("Show in Finder", #selector(showInFinder(_:)))
        add(nodes.count == 1 ? "Copy Path" : "Copy Paths", #selector(copyPaths(_:)))
        // The window can't follow its own folder.
        if nodes.first !== root {
            menu.addItem(.separator())
            if nodes.count == 1 { add("Rename…", #selector(rename(_:))) }
            add("Move to Trash", #selector(moveToTrash(_:)))
        }
        return menu
    }

    @objc private func rename(_ sender: NSMenuItem) {
        guard let node = (sender.representedObject as? [FileNode])?.first else { return }
        delegate?.sidebarDidRequestRename(node.url, isDirectory: node.isDirectory)
    }

    @objc private func moveToTrash(_ sender: NSMenuItem) {
        guard let nodes = sender.representedObject as? [FileNode] else { return }
        // What is in a selected folder goes with it.
        let selected = Set(nodes.map(ObjectIdentifier.init))
        let items = nodes.filter { node in
            let parents = sequence(first: node) { self.outlineView.parent(forItem: $0) as? FileNode }.dropFirst()
            return !parents.contains { selected.contains(ObjectIdentifier($0)) }
        }
        delegate?.sidebarDidRequestMoveToTrash(items.map(\.url))
    }

    @objc private func showInFinder(_ sender: NSMenuItem) {
        guard let nodes = sender.representedObject as? [FileNode] else { return }
        NSWorkspace.shared.activateFileViewerSelecting(nodes.map(\.url))
    }

    @objc private func copyPaths(_ sender: NSMenuItem) {
        guard let nodes = sender.representedObject as? [FileNode] else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(nodes.map(\.url.path).joined(separator: "\n"), forType: .string)
    }

    // MARK: - Outline view

    /// The first row is the folder itself, as a title: its contents follow on the same level.
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? FileNode)?.children.count ?? root!.children.count + 1
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? FileNode { return node.children[index] }
        return index == 0 ? root! : root!.children[index - 1]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? FileNode else { return false }
        return node.isDirectory && node !== root
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileNode else { return nil }
        let cell = outlineView.makeView(withIdentifier: FileCellView.identifier, owner: nil) as? FileCellView ?? FileCellView()
        cell.configure(node, isTitle: node === root)
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let row = outlineView.makeView(withIdentifier: FileRowView.identifier, owner: nil) as? FileRowView ?? FileRowView()
        row.isHoverable = (item as? FileNode) !== root
        return row
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? FileNode) !== root
    }

    /// The open file stays selected, whatever else is clicked: only a click that opens another file moves the selection.
    /// Clicks with ⌘ or ⇧ and the keyboard reach every row.
    func selectionShouldChange(in outlineView: NSOutlineView) -> Bool {
        guard let click = self.outlineView.click, !self.outlineView.isSelectingClick else { return true }
        guard let node = node(atRow: self.outlineView.row(at: click)) else { return false }
        return !node.isDirectory && node.isOpenable
    }

    func outlineViewItemDidExpand(_ notification: Notification) { selectActiveFileIfNoneSelected() }
    func outlineViewItemDidCollapse(_ notification: Notification) { selectActiveFileIfNoneSelected() }

    /// The active file may have come into view. A selection moved with the keyboard stays where it is.
    private func selectActiveFileIfNoneSelected() {
        if outlineView.selectedRow < 0 { selectActiveFile() }
    }
}

private extension FileNode {
    var isOpenable: Bool { DocumentKind.isOpenable(fileName: name) }
}

private extension NSEvent {
    var asSingleClick: NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: locationInWindow, modifierFlags: modifierFlags, timestamp: timestamp, windowNumber: windowNumber,
            context: nil, eventNumber: eventNumber, clickCount: 1, pressure: pressure
        )
    }
}

// MARK: - Views

/// Space without rows drags the window, like the title bar. It takes the mouse itself, so the text keeps the focus.
private final class SidebarView: NSView {
    private let outlineView: NSOutlineView

    init(outlineView: NSOutlineView) {
        self.outlineView = outlineView
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        let isEmpty = hit === outlineView.enclosingScrollView || hit === outlineView.superview
            || hit === outlineView && outlineView.row(at: outlineView.convert(point, from: superview)) < 0
        return isEmpty ? self : hit
    }

    /// Also from the button over the tree.
    override func scrollWheel(with event: NSEvent) {
        if let scrollView = outlineView.enclosingScrollView { scrollView.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

private final class FileOutlineView: NSOutlineView {
    /// Space between the sidebar's edge and the rows' background.
    static let rowInset: CGFloat = 8
    /// Space between the highlights of two rows. AppKit makes it part of the row views.
    static let rowGap: CGFloat = 3
    /// The divider's own room adds to it on the right.
    static let trailingRowInset: CGFloat = 3
    private static let leading: CGFloat = 12
    /// Space between the chevron and the name.
    private static let chevronGap: CGFloat = 6

    var onOpen: (() -> Void)?
    /// For the whole selection if the clicked row belongs to it, otherwise for that row alone.
    var menuForRows: ((IndexSet) -> NSMenu?)?
    /// The press of the mouse, until its release.
    private(set) var click: NSEvent?
    /// With ⌘ or ⇧, which select rows without opening them.
    var isSelectingClick: Bool { click.map { !$0.modifierFlags.isDisjoint(with: [.command, .shift]) } ?? false }
    private var menuRowViews: [FileRowView] = []

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        super.frameOfOutlineCell(atRow: row).offsetBy(dx: Self.leading, dy: 0)
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var frame = super.frameOfCell(atColumn: column, row: row)
        let isTitle = row == 0
        let x = isTitle ? Self.rowInset + 10 : frame.minX + Self.leading + Self.chevronGap
        frame.size.width = max(0, bounds.width - x - Self.trailingRowInset - 6)
        frame.origin.x = x
        return frame
    }

    func row(at event: NSEvent) -> Int {
        row(at: convert(event.locationInWindow, from: nil))
    }

    /// Of several quick clicks on a folder, AppKit drops the third. Here each one counts, so a folder opens and closes as
    /// fast as it is clicked.
    override func mouseDown(with event: NSEvent) {
        click = event
        defer { click = nil }
        let row = row(at: event)
        guard event.clickCount > 2, row >= 0, isExpandable(item(atRow: row)), let click = event.asSingleClick else { return super.mouseDown(with: event) }
        super.mouseDown(with: click)
    }

    /// Not the table's own menu: its outline around the row is square and as wide as the sidebar.
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: event)
        guard row >= 0 else { return nil }
        let rows = isRowSelected(row) ? selectedRowIndexes : [row]
        guard let menu = menuForRows?(rows) else { return nil }
        menuRowViews = rows.compactMap { rowView(atRow: $0, makeIfNecessary: false) as? FileRowView }
        return menu
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        menuRowViews.forEach { $0.isMenuOpen = true }
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        menuRowViews.forEach { $0.isMenuOpen = false }
        menuRowViews = []
    }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .carriageReturn?, .enter?: onOpen?()
        default: super.keyDown(with: event)
        }
    }

    // NSWindow would swallow Escape.
    override func cancelOperation(_ sender: Any?) {
        nextResponder?.tryToPerform(#selector(cancelOperation(_:)), with: sender)
    }
}

private final class FileCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("file")
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func configure(_ node: FileNode, isTitle: Bool) {
        label.stringValue = node.name
        label.font = .systemFont(ofSize: isTitle ? 12 : 14, weight: isTitle ? .semibold : .regular)
        label.textColor = isTitle ? Palette.textMuted : Palette.text
        alphaValue = isTitle || node.isDirectory || node.isOpenable ? 1 : 0.45
        toolTip = isTitle ? node.url.path : nil
    }
}

/// An open menu outlines its row.
private final class FileRowView: HoverRowView {
    var isMenuOpen = false {
        didSet { if isMenuOpen != oldValue { needsDisplay = true } }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isMenuOpen = false
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isMenuOpen else { return }
        let outline = path(inset: 1)
        outline.lineWidth = 2
        NSColor.controlAccentColor.setStroke()
        outline.stroke()
    }

    override func highlightPath() -> NSBezierPath { path(inset: 0) }

    private func path(inset: CGFloat) -> NSBezierPath {
        var rect = bounds.insetBy(dx: 0, dy: FileOutlineView.rowGap / 2)
        rect.origin.x += FileOutlineView.rowInset
        rect.size.width -= FileOutlineView.rowInset + FileOutlineView.trailingRowInset
        return NSBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset), xRadius: 7 - inset, yRadius: 7 - inset)
    }
}
