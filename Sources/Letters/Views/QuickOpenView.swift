import Cocoa
import LettersCore

@MainActor
protocol QuickOpenViewDelegate: AnyObject {
    func quickOpenDidChoose(_ url: URL)
    func quickOpenDidRequestClose()
    /// The field lost the focus to something else in the window.
    func quickOpenDidLoseFocus()
}

/// A search field for the names of files on glass over the window, with what it finds below. It covers the whole window,
/// so a click beside the panel closes it.
final class QuickOpenView: NSView, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static let width: CGFloat = 580
    private static let fieldHeight: CGFloat = 52
    private static let rowHeight: CGFloat = 36
    private static let maxVisibleRows = 9
    /// Around the list. With it, the corners of the rows follow those of the panel.
    static let inset: CGFloat = 8
    private static let margin: CGFloat = 20

    weak var delegate: QuickOpenViewDelegate?

    private let folder: URL?
    /// Kept while the panel is closed, so the next search starts at once.
    private var files: [SearchableFile] = []
    private var recent: [SearchableFile] = []
    private var current: URL?
    private var matches: [FileMatch] = []

    private var scanTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var isSearching = false
    /// Return was pressed before the search was done.
    private var opensFirstMatch = false

    private let glass = NSGlassEffectView()
    private let field = NSTextField()
    private let line = NSBox()
    private let emptyLabel = NSTextField(labelWithString: "No Matching Files")
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private lazy var top = glass.topAnchor.constraint(equalTo: topAnchor)
    private lazy var listHeight = scrollView.heightAnchor.constraint(equalToConstant: 0)

    init(folder: URL?) {
        self.folder = folder
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func setupViews() {
        let icon = NSImageView()
        icon.image = .symbol("magnifyingglass", pointSize: 18, weight: .medium)
        icon.contentTintColor = .secondaryLabelColor

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 20)
        field.textColor = .labelColor
        field.placeholderString = "Open File"
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.isAutomaticTextCompletionEnabled = false
        field.delegate = self
        field.setAccessibilityLabel("Open File")

        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = .separatorColor

        emptyLabel.font = .systemFont(ofSize: 14)
        emptyLabel.textColor = .secondaryLabelColor

        let column = NSTableColumn()
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.rowHeight = Self.rowHeight
        tableView.intercellSpacing = .zero
        tableView.refusesFirstResponder = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked)
        tableView.setAccessibilityLabel("Files")
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false

        let content = NSView()
        for view in [icon, field, line, emptyLabel, scrollView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        glass.translatesAutoresizingMaskIntoConstraints = false
        glass.cornerRadius = Self.fieldHeight / 2
        glass.contentView = content
        addSubview(glass)

        let width = glass.widthAnchor.constraint(equalToConstant: Self.width)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            top,
            glass.centerXAnchor.constraint(equalTo: centerXAnchor),
            width,
            glass.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -Self.margin * 2),

            icon.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            icon.widthAnchor.constraint(equalToConstant: 22),
            icon.centerYAnchor.constraint(equalTo: content.topAnchor, constant: Self.fieldHeight / 2),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            field.centerYAnchor.constraint(equalTo: icon.centerYAnchor),

            line.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.fieldHeight),
            line.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            line.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            line.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.fieldHeight),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            listHeight,

            emptyLabel.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])
        scrollView.contentInsets = NSEdgeInsets(top: Self.inset, left: 0, bottom: Self.inset, right: 0)
    }

    // MARK: - Showing

    /// `recent`: the last used files first. `current`: the one on screen, which isn't offered until it is searched for.
    func show(recent: [URL], current: URL?, titleBarHeight: CGFloat) {
        self.recent = recent.map { FileSearch.file($0, folder: folder) }
        self.current = current
        top.constant = titleBarHeight + Self.margin
        field.stringValue = ""
        opensFirstMatch = false
        search()
        isHidden = false
        alphaValue = 0
        fade(to: 1)
        window?.makeFirstResponder(field)
        scan()
    }

    func hide() {
        scanTask?.cancel()
        scanTask = nil
        searchTask?.cancel()
        isHidden = true
    }

    private func fade(to alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            animator().alphaValue = alpha
        }
    }

    // MARK: - Searching

    private func scan() {
        guard let folder else { return }
        scanTask = Task { [weak self] in
            let files = await Self.files(in: folder)
            guard !Task.isCancelled, let self else { return }
            self.files = files
            scanTask = nil
            if !field.stringValue.isEmpty { search(keepsSelection: true) }
        }
    }

    // Off the main actor.
    private nonisolated static func files(in folder: URL) async -> [SearchableFile] {
        FileSearch.files(in: folder, where: DocumentKind.isOpenable(fileName:))
    }

    private nonisolated static func matches(for query: String, recent: [SearchableFile], files: [SearchableFile]) async -> [FileMatch] {
        FileSearch.search(query, recent: recent, files: files)
    }

    /// Looks for what is in the field. Without anything there, it lists the recent files.
    private func search(keepsSelection: Bool = false) {
        searchTask?.cancel()
        let query = field.stringValue
        guard query.contains(where: { !$0.isWhitespace }) else {
            isSearching = false
            let others = recent.filter { file in current.map { FileIdentity.isSame($0, file.url) } != true }
            return show(others.map { FileMatch(file: $0) }, selecting: nil)
        }
        isSearching = true
        searchTask = Task { [weak self, recent, files] in
            let matches = await Self.matches(for: query, recent: recent, files: files)
            guard !Task.isCancelled, let self else { return }
            isSearching = false
            show(matches, selecting: keepsSelection && tableView.selectedRow > 0 ? selectedFile?.url : nil)
            if opensFirstMatch { openSelected() }
        }
    }

    private func show(_ matches: [FileMatch], selecting url: URL?) {
        self.matches = matches
        tableView.reloadData()
        let isEmpty = matches.isEmpty
        // More may come while the folder is still being read.
        emptyLabel.isHidden = !isEmpty || field.stringValue.isEmpty || scanTask != nil
        scrollView.isHidden = isEmpty
        line.isHidden = isEmpty && emptyLabel.isHidden
        layOutList()
        guard !isEmpty else { return }
        select(matches.firstIndex { $0.file.url == url } ?? 0)
    }

    override func layout() {
        super.layout()
        layOutList()
    }

    /// As high as its rows, if the window has room for them.
    private func layOutList() {
        let rows = emptyLabel.isHidden ? min(matches.count, Self.maxVisibleRows) : 1
        let height = rows == 0 ? 0 : CGFloat(rows) * Self.rowHeight + Self.inset * 2
        let room = bounds.height - top.constant - Self.fieldHeight - Self.margin
        let new = bounds.height > 0 ? max(min(height, room), 0) : height
        if listHeight.constant != new { listHeight.constant = new }
    }

    // MARK: - Choosing

    private var selectedFile: SearchableFile? {
        matches.indices.contains(tableView.selectedRow) ? matches[tableView.selectedRow].file : nil
    }

    private func select(_ row: Int) {
        guard !matches.isEmpty else { return }
        let row = min(max(row, 0), matches.count - 1)
        tableView.selectRowIndexes([row], byExtendingSelection: false)
        // The ends with the space around the list.
        if row == 0 {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: -Self.inset))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        } else {
            tableView.scrollRowToVisible(row)
        }
        // The focus stays in the field, so VoiceOver has to be told what is selected.
        if let view = tableView.view(atColumn: 0, row: row, makeIfNecessary: true) {
            field.setAccessibilitySharedFocusElements([view])
        }
    }

    private func openSelected() {
        guard !isSearching else {
            opensFirstMatch = true
            return
        }
        guard let file = selectedFile else {
            // Again when the folder has been read.
            opensFirstMatch = scanTask != nil
            return
        }
        delegate?.quickOpenDidChoose(file.url)
    }

    @objc private func rowClicked() {
        guard matches.indices.contains(tableView.clickedRow) else { return }
        delegate?.quickOpenDidChoose(matches[tableView.clickedRow].file.url)
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        opensFirstMatch = false
        search()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if !isHidden { delegate?.quickOpenDidLoseFocus() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(moveUp(_:)): select(tableView.selectedRow - 1)
        case #selector(moveDown(_:)): select(tableView.selectedRow + 1)
        case #selector(scrollPageUp(_:)), #selector(pageUp(_:)): select(tableView.selectedRow - Self.maxVisibleRows)
        case #selector(scrollPageDown(_:)), #selector(pageDown(_:)): select(tableView.selectedRow + Self.maxVisibleRows)
        case #selector(insertNewline(_:)): openSelected()
        case #selector(cancelOperation(_:)): delegate?.quickOpenDidRequestClose()
        case #selector(insertTab(_:)), #selector(insertBacktab(_:)): break  // stays in the field
        default: return false
        }
        return true
    }

    // MARK: - NSTableViewDataSource, NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: QuickOpenCell.identifier, owner: nil) as? QuickOpenCell ?? QuickOpenCell()
        cell.configure(matches[row])
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView.makeView(withIdentifier: QuickOpenRowView.identifier, owner: nil) as? QuickOpenRowView ?? QuickOpenRowView()
    }

    // MARK: - Mouse

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if !glass.frame.contains(convert(event.locationInWindow, from: nil)) { delegate?.quickOpenDidRequestClose() }
    }

    // What is below stays where it is.
    override func scrollWheel(with event: NSEvent) {}

    /// A page below would show its own cursor. WebKit leaves it alone in cursor rects.
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

/// A file's icon and name, and where it is.
private final class QuickOpenCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("file")
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let location = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)
        location.font = .systemFont(ofSize: 12)
        location.textColor = .secondaryLabelColor
        location.lineBreakMode = .byTruncatingHead
        location.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [icon, name, location] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        textField = name
        imageView = icon
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: QuickOpenView.inset + 10),
            icon.widthAnchor.constraint(equalToConstant: 22),
            icon.heightAnchor.constraint(equalToConstant: 22),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
            location.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 8),
            location.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
            location.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -QuickOpenView.inset - 12),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func configure(_ match: FileMatch) {
        let file = match.file
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let title = NSMutableAttributedString()
        let found = Set(match.positions)
        for (offset, character) in file.name.enumerated() {
            title.append(NSAttributedString(string: String(character), attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: found.contains(offset) ? .bold : .regular),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph,
            ]))
        }
        name.attributedStringValue = title
        location.stringValue = file.location
        icon.image = NSWorkspace.shared.icon(forFile: file.url.path)
        toolTip = (file.url.path as NSString).abbreviatingWithTildeInPath
        setAccessibilityLabel("\(file.name), \(file.location)")
    }
}

/// A soft fill for the selection and a fainter one on hover, like in the sidebar.
private final class QuickOpenRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("row")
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
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    override func drawBackground(in dirtyRect: NSRect) {
        if isHovered && !isSelected { fill(Palette.tabHover) }
    }

    override func drawSelection(in dirtyRect: NSRect) { fill(Palette.tabTrackHover) }

    private func fill(_ color: NSColor) {
        color.setFill()
        let rect = bounds.insetBy(dx: QuickOpenView.inset, dy: 0)
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
    }
}
