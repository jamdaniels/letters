import Cocoa
import LettersCore
import UniformTypeIdentifiers

@MainActor
protocol SidebarDelegate: AnyObject {
    /// A single click previews a file, a double click keeps its tab.
    func sidebarDidOpenFile(_ url: URL, preview: Bool)
    func sidebarDidRequestOpenFolder()
    func sidebarDidRequestSettings()
    func sidebarDidRequestRename(_ url: URL, isDirectory: Bool)
    func sidebarDidRequestMoveToTrash(_ url: URL)
}

/// The folder of the window as a tree: the folder's name, then its contents, all collapsed at first.
final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    weak var delegate: SidebarDelegate?

    private let root: FileNode?
    private var watcher: FolderWatcher?
    private let outlineView = FileOutlineView()
    private let scrollView = EditorScrollView()
    /// Floats over the end of the tree.
    private(set) lazy var settingsButton = GlassButton(symbolName: "gearshape", tooltip: "Settings (⌘,)", target: self, action: #selector(openSettings))
    /// File of the active tab, selected while it is visible in the tree.
    private var activeFile: URL?

    init(folder: URL?) {
        root = folder.map { FileNode(url: $0) }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = SidebarView(outlineView: outlineView)
        if let root {
            setupTree()
            watcher = FolderWatcher(folder: root.url) { [weak self] in self?.refresh() }
        } else {
            setupEmptyState()
        }
        view.addSubview(settingsButton)
        NSLayoutConstraint.activate([
            settingsButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: GlassButton.margin),
            settingsButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -GlassButton.margin),
        ])
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        outlineView.sizeLastColumnToFit()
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
        outlineView.allowsEmptySelection = true
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(rowClicked)
        outlineView.doubleAction = #selector(rowDoubleClicked)
        outlineView.onOpen = { [weak self] in self?.openSelectedRow() }
        outlineView.setAccessibilityLabel("Files")
        outlineView.menuForRow = { [weak self] row in self?.menu(forRow: row) }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets.bottom = GlassButton.clearance
        scrollView.documentView = outlineView
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        outlineView.reloadData()
    }

    // MARK: - Content

    func refresh() {
        guard let root else { return }
        let changed = root.refresh()
        guard !changed.isEmpty else { return }
        let selected = node(atRow: outlineView.selectedRow)
        for node in changed {
            if node === root { outlineView.reloadData() } else { outlineView.reloadItem(node, reloadChildren: true) }
        }
        let row = selected.map(outlineView.row(forItem:)) ?? -1
        if row >= 0 { outlineView.selectRowIndexes([row], byExtendingSelection: false) } else { selectActiveFile() }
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
        if row < 0 {
            outlineView.deselectAll(nil)
        } else if row != outlineView.selectedRow {
            outlineView.selectRowIndexes([row], byExtendingSelection: false)
        }
    }

    // MARK: - Actions

    private func node(atRow row: Int) -> FileNode? {
        row < 0 ? nil : outlineView.item(atRow: row) as? FileNode
    }

    @objc private func rowClicked() {
        guard let node = node(atRow: outlineView.clickedRow), node !== root else { return }
        open(node, preview: true)
        // The keyboard may have left the selection on another row.
        if node.isDirectory { selectActiveFile() }
    }

    @objc private func rowDoubleClicked() {
        guard let node = node(atRow: outlineView.clickedRow), node !== root else { return }
        // Two quick clicks open a folder and close it again.
        guard !node.isDirectory else { return rowClicked() }
        if node.isOpenable { open(node, preview: false) } else { NSWorkspace.shared.open(node.url) }
    }

    private func openSelectedRow() {
        guard let node = node(atRow: outlineView.selectedRow) else { return }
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

    private func menu(forRow row: Int) -> NSMenu? {
        guard let node = node(atRow: row) else { return nil }
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = node
        }
        add("Show in Finder", #selector(showInFinder(_:)))
        add("Copy Path", #selector(copyPath(_:)))
        // The window can't follow its own folder.
        if node !== root {
            menu.addItem(.separator())
            add("Rename…", #selector(rename(_:)))
            add("Move to Trash", #selector(moveToTrash(_:)))
        }
        return menu
    }

    @objc private func rename(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? FileNode else { return }
        delegate?.sidebarDidRequestRename(node.url, isDirectory: node.isDirectory)
    }

    @objc private func moveToTrash(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? FileNode else { return }
        delegate?.sidebarDidRequestMoveToTrash(node.url)
    }

    @objc private func showInFinder(_ sender: NSMenuItem) {
        guard let url = (sender.representedObject as? FileNode)?.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func copyPath(_ sender: NSMenuItem) {
        guard let url = (sender.representedObject as? FileNode)?.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    // MARK: - Outline view

    /// The first row is the folder itself, as a title: its contents follow on the same level.
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let root else { return 0 }
        guard let node = item as? FileNode else { return root.children.count + 1 }
        return node === root ? 0 : node.children.count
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
    /// The keyboard reaches every row.
    func selectionShouldChange(in outlineView: NSOutlineView) -> Bool {
        guard self.outlineView.isHandlingClick, let event = NSApp.currentEvent else { return true }
        let row = self.outlineView.row(at: event)
        guard let node = node(atRow: row), row != outlineView.selectedRow else { return false }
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
    /// Text and images. False for archives, videos and other files that are certainly neither.
    var isOpenable: Bool {
        let fileExtension = (name as NSString).pathExtension
        // Known code first: ".ts" is also a video format.
        guard !fileExtension.isEmpty, CodeHighlighter.language(fileExtension) == nil, let type = UTType(filenameExtension: fileExtension) else { return true }
        return ![UTType.audiovisualContent, .archive, .pdf, .font, .executable, .spreadsheet, .presentation, .database]
            .contains { type.conforms(to: $0) } || type.conforms(to: .text) || type.conforms(to: .image)
    }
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
    var menuForRow: ((Int) -> NSMenu?)?
    /// From the press of the mouse to its release.
    private(set) var isHandlingClick = false
    private weak var menuRowView: FileRowView?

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
        isHandlingClick = true
        defer { isHandlingClick = false }
        let row = row(at: event)
        guard event.clickCount > 2, row >= 0, isExpandable(item(atRow: row)), let click = event.asSingleClick else { return super.mouseDown(with: event) }
        super.mouseDown(with: click)
    }

    /// Not the table's own menu: its outline around the row is square and as wide as the sidebar.
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: event)
        guard row >= 0, let menu = menuForRow?(row) else { return nil }
        menuRowView = rowView(atRow: row, makeIfNecessary: false) as? FileRowView
        return menu
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        menuRowView?.isMenuOpen = true
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        menuRowView?.isMenuOpen = false
        menuRowView = nil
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

/// Flat rows like the tabs: a soft fill for the selection and a fainter one on hover. An open menu outlines its row.
private final class FileRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("row")
    var isHoverable = true
    var isMenuOpen = false {
        didSet { if isMenuOpen != oldValue { needsDisplay = true } }
    }
    private var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHovered = false
        isMenuOpen = false
    }

    override func mouseEntered(with event: NSEvent) { isHovered = isHoverable }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override func drawBackground(in dirtyRect: NSRect) {
        if isHovered && !isSelected { fill(Palette.tabHover) }
    }

    override func drawSelection(in dirtyRect: NSRect) {
        fill(Palette.tabTrack)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isMenuOpen else { return }
        let outline = highlightPath(inset: 1)
        outline.lineWidth = 2
        NSColor.controlAccentColor.setStroke()
        outline.stroke()
    }

    private func fill(_ color: NSColor) {
        color.setFill()
        highlightPath().fill()
    }

    private func highlightPath(inset: CGFloat = 0) -> NSBezierPath {
        var rect = bounds.insetBy(dx: 0, dy: FileOutlineView.rowGap / 2)
        rect.origin.x += FileOutlineView.rowInset
        rect.size.width -= FileOutlineView.rowInset + FileOutlineView.trailingRowInset
        return NSBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset), xRadius: 7 - inset, yRadius: 7 - inset)
    }
}
