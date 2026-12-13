import Foundation

public struct PersistedTab: Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var content: String
    /// Exact path; never trimmed.
    public var filePath: String?
    public var dirty: Bool
    public var encoding: TextEncoding
    public var diskVersion: FileVersion?
    public var editedAt: Date?
    /// Numeric tab ID from the Go prototype, used to resolve its `activeTabId`.
    var legacyID: Int?

    public init(
        id: UUID = UUID(),
        title: String = LettersDefaults.tabTitle,
        content: String = "",
        filePath: String? = nil,
        dirty: Bool = false,
        encoding: TextEncoding = .utf8,
        diskVersion: FileVersion? = nil,
        editedAt: Date? = nil
    ) {
        self.id = id
        self.title = TabRecord.sanitizeTitle(title)
        self.content = content
        self.filePath = filePath?.isEmpty == false ? filePath : nil
        self.dirty = self.filePath != nil && dirty
        self.encoding = encoding
        self.diskVersion = diskVersion
        self.editedAt = editedAt
    }

    public init(_ tab: TabRecord) {
        self.init(
            id: tab.id,
            title: tab.title,
            content: tab.content,
            filePath: tab.filePath,
            dirty: tab.dirty,
            encoding: tab.encoding,
            diskVersion: tab.diskVersion,
            editedAt: tab.editedAt
        )
    }

    /// Restores a tab from session content without reading the disk. Clean disk tabs use their content as the
    /// disk snapshot; dirty ones have none until the app loads the file (`TabRecord.updateDiskBaseline`).
    public func toTabRecord() -> TabRecord {
        TabRecord(
            id: id,
            title: title,
            content: content,
            filePath: filePath,
            dirty: dirty,
            diskSnapshot: filePath != nil && !dirty ? content : nil,
            diskVersion: diskVersion,
            encoding: encoding,
            // Sessions from before edit times were stored: fall back to the file's modification date.
            editedAt: editedAt ?? diskVersion?.modificationDate
        )
    }
}

extension PersistedTab: Codable {
    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case content
        case file_path
        case filePath
        case dirty
        case encoding
        case disk_version
        case edited_at
    }

    /// Tolerates Go (camelCase, numeric `id`), Rust and older Swift tabs. Missing or non-string content is malformed.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID(),
            title: (try? c.decodeIfPresent(String.self, forKey: .title)) ?? LettersDefaults.tabTitle,
            content: try c.decode(String.self, forKey: .content),
            filePath: try c.decodeIfPresent(String.self, forKey: .file_path) ?? c.decodeIfPresent(String.self, forKey: .filePath),
            dirty: (try? c.decodeIfPresent(Bool.self, forKey: .dirty)) ?? false,
            encoding: (try? c.decodeIfPresent(TextEncoding.self, forKey: .encoding)) ?? .utf8,
            diskVersion: try? c.decodeIfPresent(FileVersion.self, forKey: .disk_version),
            editedAt: try? c.decodeIfPresent(Date.self, forKey: .edited_at)
        )
        legacyID = try? c.decodeIfPresent(Int.self, forKey: .id)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(content, forKey: .content)
        try c.encodeIfPresent(filePath, forKey: .file_path)
        try c.encode(dirty, forKey: .dirty)
        try c.encode(encoding, forKey: .encoding)
        try c.encodeIfPresent(diskVersion, forKey: .disk_version)
        try c.encodeIfPresent(editedAt, forKey: .edited_at)
    }
}

/// Window frame stored by older Swift sessions, kept only so the app can migrate it once.
public struct LegacyWindowFrame: Decodable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var isValid: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite
            && width >= Double(LettersDefaults.minWindowWidth)
            && height >= Double(LettersDefaults.minWindowHeight)
    }
}

public struct SessionData: Equatable, Sendable {
    public static let format = "letters-swift"
    public static let version = 2

    public var tabs: [PersistedTab]
    public var activeTab: Int
    public var settings: Settings
    public var recentlyClosed: ClosedTabHistory
    /// Decoded from legacy sessions only; never written.
    public var legacyWindowFrame: LegacyWindowFrame?
    /// Malformed tab and history entries dropped while decoding.
    var skippedEntries = 0

    /// Always yields at least one tab and a valid active index.
    public init(
        tabs: [PersistedTab] = [],
        activeTab: Int = 0,
        settings: Settings = Settings(),
        recentlyClosed: ClosedTabHistory = ClosedTabHistory(),
        legacyWindowFrame: LegacyWindowFrame? = nil
    ) {
        self.tabs = tabs.isEmpty ? [PersistedTab()] : tabs
        self.activeTab = min(max(0, activeTab), self.tabs.count - 1)
        self.settings = settings
        self.recentlyClosed = recentlyClosed
        self.legacyWindowFrame = legacyWindowFrame?.isValid == true ? legacyWindowFrame : nil
    }

    public static func fromState(
        tabs: [TabRecord],
        activeIndex: Int,
        settings: Settings,
        recentlyClosed: ClosedTabHistory
    ) -> SessionData {
        SessionData(tabs: tabs.map(PersistedTab.init), activeTab: activeIndex, settings: settings, recentlyClosed: recentlyClosed)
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
        case activeTab
        case activeTabId
        case settings
        case recently_closed
        case window_frame
        case windowFrame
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

        var active = 0
        if let index = (try? c.decodeIfPresent(Int.self, forKey: .active_tab)) ?? (try? c.decodeIfPresent(Int.self, forKey: .activeTab)) {
            active = index
        } else if let legacyID = try? c.decodeIfPresent(Int.self, forKey: .activeTabId),
                  let index = tabs.firstIndex(where: { $0.legacyID == legacyID }) {
            active = index
        }

        self.init(
            tabs: tabs,
            activeTab: active,
            settings: (try? c.decodeIfPresent(Settings.self, forKey: .settings)) ?? Settings(),
            recentlyClosed: ClosedTabHistory(entries: history?.elements ?? []),
            legacyWindowFrame: (try? c.decodeIfPresent(LegacyWindowFrame.self, forKey: .window_frame))
                ?? (try? c.decodeIfPresent(LegacyWindowFrame.self, forKey: .windowFrame))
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
    }
}

/// Decodes an array element by element; malformed elements are dropped and counted.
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
        let items = try [Item](from: decoder)
        elements = items.compactMap(\.value)
        skipped = items.count - elements.count
    }
}
