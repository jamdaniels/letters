import Foundation

public struct PersistedTab: Equatable, Sendable {
    public var id: UUID
    public var content: String
    /// Exact path; never trimmed.
    public var filePath: String?
    public var dirty: Bool
    public var encoding: TextEncoding
    public var diskVersion: FileVersion?
    public var editedAt: Date?
    public var isPreview: Bool
    public var isImage: Bool
    public var isMissingUnedited: Bool

    public init(
        id: UUID = UUID(),
        content: String = "",
        filePath: String? = nil,
        dirty: Bool = false,
        encoding: TextEncoding = .utf8,
        diskVersion: FileVersion? = nil,
        editedAt: Date? = nil,
        isPreview: Bool = false,
        isImage: Bool = false,
        isMissingUnedited: Bool = false
    ) {
        self.id = id
        self.content = content
        self.filePath = filePath?.isEmpty == false ? filePath : nil
        self.dirty = self.filePath != nil && dirty
        self.encoding = encoding
        self.diskVersion = diskVersion
        self.editedAt = editedAt
        self.isPreview = isPreview
        self.isImage = isImage
        self.isMissingUnedited = isMissingUnedited
    }

    public init(_ tab: TabRecord) {
        self.init(
            id: tab.id,
            content: tab.content,
            filePath: tab.filePath,
            dirty: tab.dirty,
            encoding: tab.encoding,
            diskVersion: tab.diskVersion,
            editedAt: tab.editedAt,
            isPreview: tab.isPreview,
            isImage: tab.isImage,
            isMissingUnedited: tab.isMissingUnedited
        )
    }

    /// Restores a tab from session content without reading the disk. Clean disk tabs use their content as the
    /// disk snapshot; dirty ones have none until the app loads the file (`TabRecord.updateDiskBaseline`).
    public func toTabRecord() -> TabRecord {
        TabRecord(
            id: id,
            content: content,
            filePath: filePath,
            dirty: dirty,
            diskSnapshot: filePath != nil && !dirty ? content : nil,
            diskVersion: diskVersion,
            encoding: encoding,
            // Sessions from before edit times were stored: fall back to the file's modification date.
            editedAt: editedAt ?? diskVersion?.modificationDate,
            isPreview: isPreview,
            isImage: isImage,
            isMissingUnedited: isMissingUnedited
        )
    }
}

extension PersistedTab: Codable {
    private enum CodingKeys: String, CodingKey {
        case id
        case content
        case file_path
        case dirty
        case encoding
        case disk_version
        case edited_at
        case preview
        case image
        case missing_unedited
    }

    /// Tolerates missing or invalid optional fields. Missing or non-string content is malformed.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID(),
            content: try c.decode(String.self, forKey: .content),
            filePath: try c.decodeIfPresent(String.self, forKey: .file_path),
            dirty: (try? c.decodeIfPresent(Bool.self, forKey: .dirty)) ?? false,
            encoding: (try? c.decodeIfPresent(TextEncoding.self, forKey: .encoding)) ?? .utf8,
            diskVersion: try? c.decodeIfPresent(FileVersion.self, forKey: .disk_version),
            editedAt: try? c.decodeIfPresent(Date.self, forKey: .edited_at),
            isPreview: (try? c.decodeIfPresent(Bool.self, forKey: .preview)) ?? false,
            isImage: (try? c.decodeIfPresent(Bool.self, forKey: .image)) ?? false,
            isMissingUnedited: (try? c.decodeIfPresent(Bool.self, forKey: .missing_unedited)) ?? false
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(content, forKey: .content)
        try c.encodeIfPresent(filePath, forKey: .file_path)
        try c.encode(dirty, forKey: .dirty)
        try c.encode(encoding, forKey: .encoding)
        try c.encodeIfPresent(diskVersion, forKey: .disk_version)
        try c.encodeIfPresent(editedAt, forKey: .edited_at)
        if isPreview { try c.encode(true, forKey: .preview) }
        if isImage { try c.encode(true, forKey: .image) }
        if isMissingUnedited { try c.encode(true, forKey: .missing_unedited) }
    }
}

/// How a window was left.
public struct WindowState: Codable, Equatable, Sendable {
    /// Exact path of the folder shown in the sidebar.
    public var folder: String?
    /// Bookmark of the folder, so its drafts stay with it if it is moved in Finder.
    public var folderBookmark: Data?
    /// False once the window was closed; a folder's session is then only kept for its drafts.
    public var isOpen: Bool
    public var isSidebarVisible: Bool
    /// `NSWindow.frameDescriptor`; AppKit keeps the main window's.
    public var frame: String?

    public init(folder: String? = nil, folderBookmark: Data? = nil, isOpen: Bool = true, isSidebarVisible: Bool = false, frame: String? = nil) {
        self.folder = folder
        self.folderBookmark = folderBookmark
        self.isOpen = isOpen
        self.isSidebarVisible = isSidebarVisible
        self.frame = frame
    }

    private enum CodingKeys: String, CodingKey {
        case folder
        case folderBookmark = "folder_bookmark"
        case isOpen = "is_open"
        case isSidebarVisible = "sidebar_visible"
        case frame
    }

    /// Tolerates missing or invalid fields, so that another version's session keeps its folder.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            folder: try? c.decodeIfPresent(String.self, forKey: .folder),
            folderBookmark: try? c.decodeIfPresent(Data.self, forKey: .folderBookmark),
            isOpen: (try? c.decodeIfPresent(Bool.self, forKey: .isOpen)) ?? true,
            isSidebarVisible: (try? c.decodeIfPresent(Bool.self, forKey: .isSidebarVisible)) ?? false,
            frame: try? c.decodeIfPresent(String.self, forKey: .frame)
        )
    }
}

public struct SessionData: Equatable, Sendable {
    public static let format = "letters-swift"
    public static let version = 2

    public var tabs: [PersistedTab]
    public var activeTab: Int
    public var settings: Settings
    public var recentlyClosed: ClosedTabHistory
    public var window: WindowState
    /// Malformed tab and history entries dropped while decoding.
    var skippedEntries = 0

    /// Always yields at least one tab and a valid active index.
    public init(
        tabs: [PersistedTab] = [],
        activeTab: Int = 0,
        settings: Settings = Settings(),
        recentlyClosed: ClosedTabHistory = ClosedTabHistory(),
        window: WindowState = WindowState()
    ) {
        self.tabs = tabs.isEmpty ? [PersistedTab()] : tabs
        self.activeTab = min(max(0, activeTab), self.tabs.count - 1)
        self.settings = settings
        self.recentlyClosed = recentlyClosed
        self.window = window
    }

    /// Whether the session holds the only copy of some text.
    public var hasDrafts: Bool {
        tabs.contains { $0.dirty || ($0.filePath == nil && !$0.content.isEmpty) }
            || recentlyClosed.entries.contains { !$0.isFileReference }
    }

    public static func fromState(
        tabs: [TabRecord],
        activeIndex: Int,
        settings: Settings,
        recentlyClosed: ClosedTabHistory,
        window: WindowState = WindowState()
    ) -> SessionData {
        SessionData(tabs: tabs.map(PersistedTab.init), activeTab: activeIndex, settings: settings, recentlyClosed: recentlyClosed, window: window)
    }

    public func toTabRecords() -> [TabRecord] {
        tabs.map { $0.toTabRecord() }
    }
}

extension SessionData: Codable {
    private enum CodingKeys: String, CodingKey {
        case format
        case version
        case tabs
        case active_tab
        case settings
        case recently_closed
        case window
    }

    /// A session without any valid tab is damaged, so the caller falls back to the backup.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let lossyTabs = try c.decode(LossyArray<PersistedTab>.self, forKey: .tabs)
        var tabs = lossyTabs.elements
        guard !tabs.isEmpty else { throw DecodingError.dataCorruptedError(forKey: .tabs, in: c, debugDescription: "No valid tabs") }
        let history = try c.decodeIfPresent(LossyArray<ClosedTabHistory.Entry>.self, forKey: .recently_closed)
        var seenIDs = Set<UUID>()
        for i in tabs.indices where !seenIDs.insert(tabs[i].id).inserted {
            tabs[i].id = UUID()
        }

        self.init(
            tabs: tabs,
            activeTab: (try? c.decodeIfPresent(Int.self, forKey: .active_tab)) ?? 0,
            settings: (try? c.decodeIfPresent(Settings.self, forKey: .settings)) ?? Settings(),
            recentlyClosed: ClosedTabHistory(entries: history?.elements ?? []),
            window: (try? c.decodeIfPresent(WindowState.self, forKey: .window)) ?? WindowState()
        )
        skippedEntries = lossyTabs.skipped + (history?.skipped ?? 0)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.format, forKey: .format)
        try c.encode(Self.version, forKey: .version)
        try c.encode(tabs, forKey: .tabs)
        try c.encode(activeTab, forKey: .active_tab)
        try c.encode(settings, forKey: .settings)
        try c.encode(recentlyClosed, forKey: .recently_closed)
        try c.encode(window, forKey: .window)
    }
}

/// Decodes an array element by element; malformed elements are dropped and counted. Anything but an array counts as one.
struct LossyArray<Element: Decodable>: Decodable {
    private struct Item: Decodable {
        let value: Element?

        init(from decoder: any Decoder) throws {
            value = try? Element(from: decoder)
        }
    }

    let elements: [Element]
    let skipped: Int

    init(from decoder: any Decoder) throws {
        guard let items = try? [Item](from: decoder) else {
            (elements, skipped) = ([], 1)
            return
        }
        elements = items.compactMap(\.value)
        skipped = items.count - elements.count
    }
}
