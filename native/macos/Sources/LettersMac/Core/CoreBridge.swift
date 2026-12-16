import CLettersCore
import Foundation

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

enum EditorDefaults {
    static let minFontSize = Int(LETTERS_FONT_SIZE_MIN)
    static let maxFontSize = Int(LETTERS_FONT_SIZE_MAX)
    static let defaultFontSize = Int(LETTERS_FONT_SIZE_DEFAULT)
    static let defaultWindowWidth: CGFloat = 900
    static let defaultWindowHeight: CGFloat = 640
    static let minWindowWidth: CGFloat = 520
    static let minWindowHeight: CGFloat = 380
    static let placeholder = "Start writing..."
}

struct TabPresentation: Equatable, Sendable {
    let id: UInt64
    let title: String
}

/// Owns the opaque `LettersCore*` pointer so background save tasks can safely reference it
/// without retaining `CoreBridge`, and `letters_core_free` runs only after all saves finish.
/// Kept outside `@MainActor` so closures executed on `saveQueue` never inherit main-actor isolation.
private final class CoreHandle: @unchecked Sendable {
    let ptr: OpaquePointer
    private let saveQueue = DispatchQueue(label: "app.letters.core.save", qos: .utility)

    init(_ ptr: OpaquePointer) {
        self.ptr = ptr
    }

    deinit {
        letters_core_free(ptr)
    }

    func saveSync() -> Bool {
        saveQueue.sync {
            letters_core_save(self.ptr) == 0
        }
    }

    func scheduleSave(after delay: TimeInterval) -> DispatchWorkItem {
        let work = DispatchWorkItem { [self] in
            _ = letters_core_save(self.ptr)
        }
        saveQueue.asyncAfter(deadline: .now() + delay, execute: work)
        return work
    }
}

/// Main-actor Swift bridge over `letters_core.h`, with debounced background autosave
/// and synchronous flush on quit.
@MainActor
final class CoreBridge {
    private static let autosaveDebounceSeconds: TimeInterval = 0.45

    private let handle: CoreHandle
    private var pendingSave: DispatchWorkItem?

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

    // MARK: - Tabs (read)

    var tabCount: Int {
        Int(letters_core_tab_count(handle.ptr))
    }

    var activeIndex: Int {
        Int(letters_core_active_index(handle.ptr))
    }

    var activeTabId: UInt64 {
        tabId(at: activeIndex)
    }

    func tabId(at index: Int) -> UInt64 {
        guard index >= 0 else { return 0 }
        return letters_core_tab_id(handle.ptr, index)
    }

    func tabTitle(at index: Int) -> String {
        guard index >= 0, let cStr = letters_core_tab_title(handle.ptr, index) else {
            return ""
        }
        defer { letters_core_string_free(cStr) }
        return String(cString: cStr)
    }

    func tabContent(at index: Int) -> String {
        guard index >= 0, let cStr = letters_core_tab_content(handle.ptr, index) else {
            return ""
        }
        defer { letters_core_string_free(cStr) }
        return String(cString: cStr)
    }

    func index(of id: UInt64) -> Int? {
        let count = tabCount
        for idx in 0..<count where tabId(at: idx) == id {
            return idx
        }
        return nil
    }

    func tabsSnapshot() -> [TabPresentation] {
        let count = tabCount
        var result: [TabPresentation] = []
        result.reserveCapacity(count)
        for idx in 0..<count {
            result.append(TabPresentation(id: tabId(at: idx), title: tabTitle(at: idx)))
        }
        return result
    }

    // MARK: - Tabs (mutate)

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
    func closeTab(at index: Int) -> Bool {
        guard index >= 0 else { return false }
        return letters_core_close_tab(handle.ptr, index)
    }

    @discardableResult
    func setTabContent(id: UInt64, content: String) -> Bool {
        content.withCString { cStr in
            letters_core_set_tab_content(handle.ptr, id, cStr)
        }
    }

    // MARK: - Settings

    var theme: ThemePref {
        get {
            ThemePref(rawValue: letters_core_theme(handle.ptr)) ?? .auto
        }
        set {
            letters_core_set_theme(handle.ptr, newValue.rawValue)
        }
    }

    var fontSize: Int {
        get {
            Int(letters_core_font_size(handle.ptr))
        }
        set {
            _ = letters_core_set_font_size(handle.ptr, UInt8(clamping: newValue))
        }
    }

    @discardableResult
    func setFontSize(_ size: Int) -> Int {
        Int(letters_core_set_font_size(handle.ptr, UInt8(clamping: size)))
    }

    @discardableResult
    func zoomIn() -> Int {
        setFontSize(fontSize + 1)
    }

    @discardableResult
    func zoomOut() -> Int {
        setFontSize(fontSize - 1)
    }

    @discardableResult
    func zoomReset() -> Int {
        setFontSize(EditorDefaults.defaultFontSize)
    }

    // MARK: - Persistence

    /// Thread-safe synchronous save serialized with any background autosave.
    @discardableResult
    func save() -> Bool {
        handle.saveSync()
    }

    /// Schedules a debounced (~450 ms) background save on the serial utility queue.
    func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = handle.scheduleSave(after: Self.autosaveDebounceSeconds)
    }

    /// Cancels any pending debounced save and flushes synchronously on quit.
    @discardableResult
    func flushSaveSync() -> Bool {
        pendingSave?.cancel()
        pendingSave = nil
        return handle.saveSync()
    }
}
