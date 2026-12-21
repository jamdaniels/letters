import CLettersCore
import Foundation

// MARK: - Shared Model Types

enum ThemePref: UInt8, CaseIterable, Equatable, Sendable {
    case auto = 0
    case dark = 1
    case light = 2

    var label: String {
        switch self {
        case .auto: "Auto"
        case .dark: "Dark"
        case .light: "Light"
        }
    }
}

enum FontPreset: UInt8, CaseIterable, Equatable, Sendable {
    case sans = 0
    case mono = 1
    case serif = 2

    var label: String {
        switch self {
        case .sans: "Sans"
        case .mono: "Mono"
        case .serif: "Serif"
        }
    }
}

enum TextEncoding: UInt8, Equatable, Sendable {
    case utf8 = 0
    case utf8BOM = 1
    case utf16LE = 2
    case utf16BE = 3
}

enum EditorDefaults {
    static let tabTitle = "Untitled"
    static let placeholder = "Start writing..."
    static let fontSize = Int(LETTERS_FONT_SIZE_DEFAULT)
    static let minFontSize = Int(LETTERS_FONT_SIZE_MIN)
    static let maxFontSize = Int(LETTERS_FONT_SIZE_MAX)
    static let defaultWindowSize = NSSize(width: 900, height: 640)
    static let minWindowSize = NSSize(width: 520, height: 380)
    static let autosaveDebounceSeconds: TimeInterval = 0.45
    /// Longest time uninterrupted typing can postpone an autosave.
    static let autosaveMaxDelaySeconds: TimeInterval = 5
}

struct SettingsSnapshot: Equatable, Sendable {
    var theme: ThemePref
    var fontSize: Int
    var fontPreset: FontPreset
    var customFont: String
    var spellcheck: Bool
}

struct TabPresentation: Equatable, Sendable {
    let id: UInt64
    let title: String
    let filePath: String?
    let isDirty: Bool
    let editedAt: Date?
    let revision: UInt64
    let suggestedFilename: String

    var fileURL: URL? {
        filePath.map { URL(fileURLWithPath: $0) }
    }
}

struct FindResult: Equatable, Sendable {
    let query: String
    let matches: [NSRange]
    let activeIndex: Int?

    var activeRange: NSRange? {
        guard let activeIndex, matches.indices.contains(activeIndex) else { return nil }
        return matches[activeIndex]
    }

    var counterLabel: String {
        if query.isEmpty { return "" }
        if matches.isEmpty { return "0 matches" }
        return "\((activeIndex ?? 0) + 1) / \(matches.count)"
    }

    /// Indices of the matches overlapping `range`. Matches are in text order, so a binary search finds the first.
    func matchIndices(overlapping range: NSRange) -> Range<Int> {
        var low = 0
        var high = matches.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(matches[middle]) <= range.location { low = middle + 1 } else { high = middle }
        }
        let end = matches[low...].firstIndex { $0.location >= NSMaxRange(range) } ?? matches.count
        return low..<end
    }

    static func empty(query: String = "") -> FindResult {
        FindResult(query: query, matches: [], activeIndex: nil)
    }

    func stepping(forward: Bool) -> FindResult {
        let count = matches.count
        guard count > 0 else { return self }
        let next = activeIndex.map { forward ? ($0 + 1) % count : ($0 - 1 + count) % count }
            ?? (forward ? 0 : count - 1)
        return FindResult(query: query, matches: matches, activeIndex: next)
    }
}

enum SessionLoadStatus: Equatable, Sendable {
    case fresh
    case loaded
    case recovered(skippedEntries: Int)
    case failed(String)
}

enum OpenFileOutcome: Equatable, Sendable {
    case alreadyOpen(tabID: UInt64, index: Int)
    case reusedUntouched(tabID: UInt64, index: Int)
    case appended(tabID: UInt64, index: Int)
}

enum DiskSaveOutcome: Equatable, Sendable {
    case saved
    case conflict
    case failed(String)
}

enum DiskStatus: Equatable, Sendable {
    case unchanged
    case changed
    case missing
    case notFileBacked
    case notFound
}

enum ClosedTabAction: Equatable, Sendable {
    case empty
    case reopenedScratchpad(tabID: UInt64)
    case needsDiskLoad(filePath: String, targetIndex: Int)
}

/// Owns a `LettersLoadedDoc*` decoded off-lock by `letters_core_disk_read`.
final class LoadedDocumentHandle: @unchecked Sendable {
    let ptr: OpaquePointer

    init(_ ptr: OpaquePointer) {
        self.ptr = ptr
    }

    deinit {
        letters_core_loaded_doc_free(ptr)
    }
}

struct CoreError: LocalizedError, Sendable {
    let message: String
    let code: Int32

    init(message: String, code: Int32 = -1) {
        self.message = message
        self.code = code
    }

    var errorDescription: String? { message }
}

// MARK: - FFI String Helper

private func takeOwnedString(_ ptr: UnsafeMutablePointer<CChar>?) -> String? {
    guard let ptr else { return nil }
    defer { letters_core_string_free(ptr) }
    return String(cString: ptr)
}

// MARK: - Thread-Safe Opaque Handle

/// Owns the opaque `LettersCore*` pointer and serial utility save queue so background tasks
/// can safely reference it without retaining `CoreBridge` or inheriting `@MainActor` isolation.
private final class CoreHandle: @unchecked Sendable {
    let ptr: OpaquePointer
    let saveQueue = DispatchQueue(label: "app.letters.core.save", qos: .utility)

    init(_ ptr: OpaquePointer) {
        self.ptr = ptr
    }

    deinit {
        letters_core_free(ptr)
    }

    private func performSave() -> Result<Void, CoreError> {
        if letters_core_save(ptr) == 0 {
            return .success(())
        }
        let message = takeOwnedString(letters_core_last_save_error(ptr)) ?? "Couldn’t save session."
        return .failure(CoreError(message: message))
    }

    func saveAsync(completion: @escaping @Sendable (Result<Void, CoreError>) -> Void) {
        saveQueue.async { [self] in
            let result = self.performSave()
            completion(result)
        }
    }

    func saveSync() throws {
        let result: Result<Void, CoreError> = saveQueue.sync {
            self.performSave()
        }
        try result.get()
    }

    func saveCopySync(to url: URL) throws {
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = url.path.withCString { cPath in
            letters_core_save_copy(ptr, cPath, &errPtr)
        }
        let errMsg = takeOwnedString(errPtr)
        if rc != 0 {
            throw CoreError(message: errMsg ?? "Couldn’t save session copy.", code: rc)
        }
    }

    func checkDiskStatus(id: UInt64) -> DiskStatus {
        switch letters_core_tab_check_disk_status(ptr, id) {
        case LETTERS_DISK_STATUS_UNCHANGED: .unchanged
        case LETTERS_DISK_STATUS_CHANGED: .changed
        case LETTERS_DISK_STATUS_MISSING: .missing
        case LETTERS_DISK_STATUS_NOT_FILE_BACKED: .notFileBacked
        default: .notFound
        }
    }

    func saveTabToDisk(id: UInt64, destinationPath: String?, overwrite: Bool) -> DiskSaveOutcome {
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc: Int32
        if let destinationPath {
            rc = destinationPath.withCString { cPath in
                letters_core_disk_save_tab(ptr, id, cPath, overwrite, &errPtr)
            }
        } else {
            rc = letters_core_disk_save_tab(ptr, id, nil, overwrite, &errPtr)
        }
        let errMsg = takeOwnedString(errPtr)
        switch rc {
        case LETTERS_SAVE_OK:
            return .saved
        case LETTERS_SAVE_CONFLICT:
            return .conflict
        default:
            return .failed(errMsg ?? "Couldn’t save file.")
        }
    }

    func wordCount(id: UInt64) -> Int {
        Int(letters_core_tab_word_count(ptr, id))
    }
}

// MARK: - Main-Actor Core Bridge

/// Main-actor Swift bridge over `letters_core.h`. All state, dirty tracking, encoding, disk I/O,
/// conflict checks, Find, word counting, closed-tab history, and session persistence live in Rust.
@MainActor
final class CoreBridge {
    private let handle: CoreHandle
    private var pendingSaveTask: Task<Void, Never>?
    /// When the oldest unsaved change must be written.
    private var saveDeadline: ContinuousClock.Instant?
    private var failureReported = false

    /// Fires once per failure streak until a save succeeds or `retrySave()` is called.
    var onSaveFailure: ((String) -> Void)?

    init(sessionPath: String? = nil) {
        let raw: OpaquePointer?
        if let sessionPath {
            raw = sessionPath.withCString { letters_core_open($0) }
        } else {
            raw = letters_core_open(nil)
        }
        guard let ptr = raw else {
            fatalError("letters_core_open returned NULL")
        }
        self.handle = CoreHandle(ptr)
    }

    // MARK: - Session Load Status

    var loadStatus: SessionLoadStatus {
        switch letters_core_load_status(handle.ptr) {
        case UInt8(LETTERS_LOAD_LOADED):
            return .loaded
        case UInt8(LETTERS_LOAD_RECOVERED):
            return .recovered(skippedEntries: Int(letters_core_load_skipped_entries(handle.ptr)))
        case UInt8(LETTERS_LOAD_FAILED):
            let err = takeOwnedString(letters_core_load_error(handle.ptr)) ?? "Couldn’t restore your session."
            return .failed(err)
        default:
            return .fresh
        }
    }

    var damagedCopyURL: URL? {
        takeOwnedString(letters_core_damaged_copy_path(handle.ptr)).map { URL(fileURLWithPath: $0) }
    }

    var sessionURL: URL? {
        takeOwnedString(letters_core_session_path(handle.ptr)).map { URL(fileURLWithPath: $0) }
    }

    var isReadOnly: Bool {
        letters_core_is_read_only(handle.ptr)
    }

    var isSafeToSave: Bool {
        !isReadOnly
    }

    // MARK: - Tabs (Read)

    var tabCount: Int {
        Int(letters_core_tab_count(handle.ptr))
    }

    var activeIndex: Int {
        Int(letters_core_active_index(handle.ptr))
    }

    var activeTabID: UInt64 {
        tabID(at: activeIndex)
    }

    var activeTab: TabPresentation? {
        tabSnapshot(at: activeIndex)
    }

    func tabID(at index: Int) -> UInt64 {
        guard index >= 0 else { return 0 }
        return letters_core_tab_id(handle.ptr, index)
    }

    func tabsSnapshot() -> [TabPresentation] {
        let count = tabCount
        var result: [TabPresentation] = []
        result.reserveCapacity(count)
        for idx in 0..<count {
            if let tab = tabSnapshot(at: idx) {
                result.append(tab)
            }
        }
        return result
    }

    func tabSnapshot(at index: Int) -> TabPresentation? {
        guard index >= 0, index < tabCount else { return nil }
        let id = letters_core_tab_id(handle.ptr, index)
        guard id != 0 else { return nil }
        let title = takeOwnedString(letters_core_tab_title(handle.ptr, index)) ?? EditorDefaults.tabTitle
        let filePath = takeOwnedString(letters_core_tab_file_path(handle.ptr, index))
        let isDirty = letters_core_tab_is_dirty(handle.ptr, index)
        var editedSecs: Double = 0
        let hasEdited = letters_core_tab_edited_at(handle.ptr, index, &editedSecs)
        let editedAt = hasEdited ? Date(timeIntervalSince1970: editedSecs) : nil
        let revision = letters_core_tab_revision(handle.ptr, index)
        let suggestedFilename = takeOwnedString(letters_core_tab_suggested_filename(handle.ptr, index))
            ?? "\(EditorDefaults.tabTitle).txt"
        return TabPresentation(
            id: id,
            title: title,
            filePath: filePath,
            isDirty: isDirty,
            editedAt: editedAt,
            revision: revision,
            suggestedFilename: suggestedFilename
        )
    }

    func tabSnapshot(id: UInt64) -> TabPresentation? {
        guard let idx = index(of: id) else { return nil }
        return tabSnapshot(at: idx)
    }

    func index(of id: UInt64) -> Int? {
        let count = tabCount
        for idx in 0..<count where letters_core_tab_id(handle.ptr, idx) == id {
            return idx
        }
        return nil
    }

    func tabContent(at index: Int) -> String {
        guard index >= 0 else { return "" }
        return takeOwnedString(letters_core_tab_content(handle.ptr, index)) ?? ""
    }

    func tabContent(id: UInt64) -> String {
        guard let idx = index(of: id) else { return "" }
        return tabContent(at: idx)
    }

    func indexOfTab(linkedTo url: URL, excluding excludedID: UInt64 = 0) -> Int? {
        let idx = url.path.withCString { cPath in
            letters_core_tab_index_for_path(handle.ptr, cPath, excludedID)
        }
        guard idx >= 0, idx < tabCount else { return nil }
        return idx
    }

    var closedTabCount: Int {
        Int(letters_core_closed_tab_count(handle.ptr))
    }

    func tabUtf16Length(id: UInt64) -> Int {
        Int(letters_core_tab_utf16_len(handle.ptr, id))
    }

    // MARK: - Tabs (Mutate)

    @discardableResult
    func newTab() -> UInt64 {
        letters_core_new_tab(handle.ptr)
    }

    @discardableResult
    func selectTab(at index: Int) -> Bool {
        guard index >= 0 else { return false }
        return letters_core_select_tab(handle.ptr, index)
    }

    @discardableResult
    func selectTab(id: UInt64) -> Bool {
        letters_core_select_tab_by_id(handle.ptr, id)
    }

    @discardableResult
    func selectTabShortcut(_ number: Int) -> Bool {
        guard (1...9).contains(number) else { return false }
        return letters_core_select_tab_shortcut(handle.ptr, UInt8(number))
    }

    @discardableResult
    func selectNextTab() -> Bool {
        letters_core_select_next_tab(handle.ptr)
    }

    @discardableResult
    func selectPreviousTab() -> Bool {
        letters_core_select_prev_tab(handle.ptr)
    }

    @discardableResult
    func renameTab(id: UInt64, to title: String) -> Bool {
        title.withCString { cTitle in
            letters_core_rename_tab(handle.ptr, id, cTitle)
        }
    }

    @discardableResult
    func moveTab(id: UInt64, to index: Int) -> Bool {
        guard index >= 0 else { return false }
        return letters_core_move_tab(handle.ptr, id, index)
    }

    @discardableResult
    func closeTab(at index: Int) -> Bool {
        guard index >= 0 else { return false }
        return letters_core_close_tab(handle.ptr, index)
    }

    @discardableResult
    func closeTabs(ids: [UInt64]) -> Int {
        guard !ids.isEmpty else { return 0 }
        return ids.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return 0 }
            return Int(letters_core_close_tabs(handle.ptr, base, buffer.count))
        }
    }

    func popClosedTab() -> ClosedTabAction {
        var tabID: UInt64 = 0
        var pathPtr: UnsafeMutablePointer<CChar>?
        var targetIndex: Int = 0
        let rc = letters_core_pop_closed_tab(handle.ptr, &tabID, &pathPtr, &targetIndex)
        let path = takeOwnedString(pathPtr)
        switch rc {
        case LETTERS_CLOSED_REOPENED_SCRATCHPAD:
            return .reopenedScratchpad(tabID: tabID)
        case LETTERS_CLOSED_NEEDS_DISK_LOAD:
            guard let path else { return .empty }
            return .needsDiskLoad(filePath: path, targetIndex: targetIndex)
        default:
            return .empty
        }
    }

    @discardableResult
    func setTabContent(id: UInt64, content: String) -> Bool {
        content.withCString { cStr in
            letters_core_set_tab_content(handle.ptr, id, cStr)
        }
    }

    // MARK: - Disk File Operations

    nonisolated static func readDocument(at url: URL) async throws -> LoadedDocumentHandle {
        let path = url.path
        return try await Task.detached(priority: .userInitiated) {
            var errCode: Int32 = LETTERS_FILE_ERR_OK
            var errPtr: UnsafeMutablePointer<CChar>?
            let raw = path.withCString { cPath in
                letters_core_disk_read(cPath, &errCode, &errPtr)
            }
            let errMsg = takeOwnedString(errPtr)
            guard let raw else {
                throw CoreError(message: errMsg ?? "Couldn’t read file.", code: errCode)
            }
            return LoadedDocumentHandle(raw)
        }.value
    }

    func openLoadedDocument(url: URL, doc: LoadedDocumentHandle) -> OpenFileOutcome? {
        var tabID: UInt64 = 0
        var index: Int = 0
        let rc = url.path.withCString { cPath in
            letters_core_open_loaded_doc(handle.ptr, cPath, doc.ptr, &tabID, &index)
        }
        switch rc {
        case LETTERS_OPEN_ALREADY_OPEN:
            return .alreadyOpen(tabID: tabID, index: index)
        case LETTERS_OPEN_REUSED_UNTOUCHED:
            return .reusedUntouched(tabID: tabID, index: index)
        case LETTERS_OPEN_APPENDED:
            return .appended(tabID: tabID, index: index)
        default:
            return nil
        }
    }

    @discardableResult
    func insertLoadedDocument(url: URL, doc: LoadedDocumentHandle, at index: Int) -> UInt64 {
        let clampedIndex = max(0, index)
        return url.path.withCString { cPath in
            letters_core_insert_loaded_doc_at(handle.ptr, cPath, doc.ptr, clampedIndex)
        }
    }

    func tabVersionMatches(id: UInt64, doc: LoadedDocumentHandle) -> Bool {
        letters_core_tab_version_matches_doc(handle.ptr, id, doc.ptr)
    }

    func tabContentMatches(id: UInt64, doc: LoadedDocumentHandle) -> Bool {
        letters_core_tab_content_matches_doc(handle.ptr, id, doc.ptr)
    }

    @discardableResult
    func reloadTab(id: UInt64, from doc: LoadedDocumentHandle) -> Bool {
        letters_core_reload_tab_from_doc(handle.ptr, id, doc.ptr)
    }

    @discardableResult
    func updateTabBaseline(id: UInt64, from doc: LoadedDocumentHandle) -> Bool {
        letters_core_update_tab_baseline_from_doc(handle.ptr, id, doc.ptr)
    }

    @discardableResult
    func markTabDiskMissing(id: UInt64) -> Bool {
        letters_core_mark_tab_disk_missing(handle.ptr, id)
    }

    func checkDiskStatusAsync(id: UInt64) async -> DiskStatus {
        guard index(of: id) != nil else { return .notFound }
        let handle = self.handle
        return await Task.detached(priority: .utility) {
            handle.checkDiskStatus(id: id)
        }.value
    }

    func saveTabToDiskAsync(id: UInt64, destination: URL?, overwrite: Bool) async -> DiskSaveOutcome {
        let handle = self.handle
        let destPath = destination?.path
        return await Task.detached(priority: .userInitiated) {
            handle.saveTabToDisk(id: id, destinationPath: destPath, overwrite: overwrite)
        }.value
    }

    // MARK: - Settings

    func settingsSnapshot() -> SettingsSnapshot {
        SettingsSnapshot(
            theme: theme,
            fontSize: fontSize,
            fontPreset: fontPreset,
            customFont: customFont,
            spellcheck: spellcheck
        )
    }

    var theme: ThemePref {
        ThemePref(rawValue: letters_core_theme(handle.ptr)) ?? .auto
    }

    func setTheme(_ theme: ThemePref) {
        letters_core_set_theme(handle.ptr, theme.rawValue)
    }

    var fontSize: Int {
        Int(letters_core_font_size(handle.ptr))
    }

    @discardableResult
    func setFontSize(_ size: Int) -> Int {
        Int(letters_core_set_font_size(handle.ptr, UInt8(clamping: size)))
    }

    @discardableResult
    func zoomIn() -> Int {
        Int(letters_core_zoom_in(handle.ptr))
    }

    @discardableResult
    func zoomOut() -> Int {
        Int(letters_core_zoom_out(handle.ptr))
    }

    @discardableResult
    func zoomReset() -> Int {
        Int(letters_core_zoom_reset(handle.ptr))
    }

    var fontPreset: FontPreset {
        FontPreset(rawValue: letters_core_font_preset(handle.ptr)) ?? .sans
    }

    func setFontPreset(_ preset: FontPreset) {
        letters_core_set_font_preset(handle.ptr, preset.rawValue)
    }

    var customFont: String {
        takeOwnedString(letters_core_custom_font(handle.ptr)) ?? ""
    }

    func setCustomFont(_ name: String) {
        name.withCString { cName in
            letters_core_set_custom_font(handle.ptr, cName)
        }
    }

    var spellcheck: Bool {
        letters_core_spellcheck(handle.ptr)
    }

    func setSpellcheck(_ enabled: Bool) {
        letters_core_set_spellcheck(handle.ptr, enabled)
    }

    // MARK: - Find & Stats

    func findInTab(id: UInt64, query: String, preferredCaretUTF16: Int) -> FindResult {
        guard !query.isEmpty else { return .empty() }
        let caret = max(0, preferredCaretUTF16)
        let raw = query.withCString { cQuery in
            letters_core_find_in_tab(handle.ptr, id, cQuery, caret)
        }
        defer { letters_core_find_result_free(raw) }
        guard raw.count > 0, let rangesPtr = raw.ranges else {
            return .empty(query: query)
        }
        let buffer = UnsafeBufferPointer(start: rangesPtr, count: raw.count)
        var matches: [NSRange] = []
        matches.reserveCapacity(raw.count)
        for item in buffer {
            matches.append(NSRange(location: item.location, length: item.length))
        }
        let activeIndex: Int? = raw.has_active ? Int(raw.active_index) : nil
        return FindResult(query: query, matches: matches, activeIndex: activeIndex)
    }

    func wordCountSync(id: UInt64) -> Int {
        Int(letters_core_tab_word_count(handle.ptr, id))
    }

    func wordCountAsync(id: UInt64) async -> Int {
        let handle = self.handle
        return await Task.detached(priority: .utility) {
            handle.wordCount(id: id)
        }.value
    }

    // MARK: - Session Persistence

    /// Schedules a debounced background save on the serial utility queue, never postponed longer than
    /// `autosaveMaxDelaySeconds`. No-op when read-only.
    func scheduleSave() {
        guard isSafeToSave else { return }
        pendingSaveTask?.cancel()
        let now = ContinuousClock.now
        let deadline = saveDeadline ?? now + .seconds(EditorDefaults.autosaveMaxDelaySeconds)
        saveDeadline = deadline
        let fireTime = min(now + .seconds(EditorDefaults.autosaveDebounceSeconds), deadline)
        pendingSaveTask = Task { [weak self] in
            try? await Task.sleep(until: fireTime)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// Cancels any pending debounce and runs an asynchronous save on the serial utility queue.
    func saveNow() {
        guard isSafeToSave else { return }
        cancelPendingSave()
        handle.saveAsync { [weak self] result in
            Task { @MainActor in
                self?.handleSaveFinished(result)
            }
        }
    }

    /// Resets failure deduplication and saves immediately.
    func retrySave() {
        failureReported = false
        saveNow()
    }

    /// Cancels any pending debounce and flushes synchronously on the serial utility queue.
    func flushSaveSync() throws {
        guard isSafeToSave else {
            throw CoreError(message: "Letters isn’t saving the session because the previous one couldn’t be restored.")
        }
        cancelPendingSave()
        try handle.saveSync()
        failureReported = false
    }

    private func cancelPendingSave() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        saveDeadline = nil
    }

    func saveSessionCopy(to url: URL) throws {
        try handle.saveCopySync(to: url)
    }

    func saveSessionCopyAsync(to url: URL) async throws {
        let handle = self.handle
        try await Task.detached(priority: .userInitiated) {
            try handle.saveCopySync(to: url)
        }.value
    }

    private func handleSaveFinished(_ result: Result<Void, CoreError>) {
        switch result {
        case .success:
            failureReported = false
        case .failure(let error):
            guard !failureReported else { return }
            failureReported = true
            onSaveFailure?(error.message)
        }
    }
}
