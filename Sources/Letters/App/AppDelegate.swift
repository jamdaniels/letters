import Cocoa
import LettersCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, MainWindowHost, SettingsWindowDelegate {
    /// Notes and loose files. Exists as long as the app runs; closing it only hides it.
    private var mainWindowController: MainWindowController?
    /// One window per open folder, and further windows without one.
    private var otherControllers: [MainWindowController] = []
    private lazy var settingsController = SettingsController()
    private var settingsWindowController: SettingsWindowController?
    private var pendingOpenURLs: [URL] = []
    /// Menus don't keep their delegate.
    private(set) lazy var recentsMenu = RecentsMenu(target: self)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make(appDelegate: self)

        settingsController.onChange = { [weak self] in self?.settingsDidChange($0) }

        let url = SessionStore.defaultSessionURL()
        let session = SessionStore.load(from: url)
        let controller = MainWindowController(session: session, sessionURL: url, settings: settingsController.settings)
        controller.host = self
        mainWindowController = controller
        let restored = restoreFolderWindows() + restoreOtherWindows()
        let urls = pendingOpenURLs + commandLineURLs()
        pendingOpenURLs.removeAll()
        if case .fresh = session.status, restored.isEmpty, urls.isEmpty { controller.openDocumentation() }
        if session.session.window.isOpen || restored.isEmpty { showMainWindow() }
        restored.forEach { $0.showWindow(nil) }
        ([controller] + restored).forEach { $0.didFinishLaunching() }

        open(urls)
        NSApp.activate()
        Updater.shared.start()
    }

    // MARK: - Windows

    private var controllers: [MainWindowController] {
        (mainWindowController.map { [$0] } ?? []) + otherControllers
    }

    /// The window commands apply to: the frontmost one, or the main window if none is visible.
    private var activeController: MainWindowController? {
        (NSApp.mainWindow?.windowController as? MainWindowController)
            ?? NSApp.orderedWindows.compactMap { $0.isVisible ? $0.windowController as? MainWindowController : nil }.first
            ?? mainWindowController
    }

    /// Folder windows that were open when the app quit.
    private func restoreFolderWindows() -> [MainWindowController] {
        SessionStore.folderSessionURLs().compactMap { url in
            guard !SessionStore.isClosedFolderSession(at: url) else { return nil }
            var session = SessionStore.load(from: url)
            guard let path = session.session.window.folder else {
                // Unreadable, and without its folder there is nothing to show. A copy was kept.
                if session.damagedCopyURL != nil { SessionStore.remove(at: url) }
                return nil
            }
            guard session.session.window.isOpen else { return nil }
            var folder = URL(fileURLWithPath: path)
            var sessionURL = url
            if !FileManager.default.fileExists(atPath: path),
               let bookmark = session.session.window.folderBookmark,
               let moved = SessionStore.resolveFolderBookmark(bookmark),
               FileManager.default.fileExists(atPath: moved.path),
               !moved.pathComponents.contains(".Trash") {
                folder = moved
                session.session.window.folder = moved.path
                session.session.window.folderBookmark = (try? moved.bookmarkData()) ?? bookmark
                let target = SessionStore.sessionURL(forFolder: moved)
                if target != url, !FileManager.default.fileExists(atPath: target.path), case .loaded = session.status {
                    if (try? SessionStore.save(session.session, to: target)) != nil {
                        SessionStore.remove(at: url)
                        sessionURL = target
                    }
                }
            }
            return makeController(session: session, sessionURL: sessionURL, folder: folder)
        }
    }

    /// Further windows without a folder. Their sessions exist only while they are open.
    private func restoreOtherWindows() -> [MainWindowController] {
        SessionStore.windowSessionURLs().map { makeController(session: SessionStore.load(from: $0), sessionURL: $0) }
    }

    private func makeController(session: SessionLoadResult, sessionURL: URL, folder: URL? = nil) -> MainWindowController {
        let controller = MainWindowController(
            session: session, sessionURL: sessionURL, folder: folder, isMain: false, settings: settingsController.settings
        )
        controller.host = self
        otherControllers.append(controller)
        return controller
    }

    /// Shows the folder's window, or opens one with the drafts left in it.
    func openFolder(_ url: URL) {
        let folder = url.standardizedFileURL
        noteRecent(folder)
        if let open = otherControllers.first(where: { $0.folderURL.map { FileIdentity.isSame($0, folder) } == true }) {
            open.showWindow(nil)
            return
        }
        let sessionURL = SessionStore.locateFolderSession(for: folder)
        var session = SessionStore.load(from: sessionURL)
        session.session.window = WindowState(
            folder: folder.path,
            folderBookmark: (try? folder.bookmarkData()) ?? session.session.window.folderBookmark,
            isSidebarVisible: true,
            frame: session.session.window.frame
        )
        openController(session: session, sessionURL: sessionURL, folder: folder)
    }

    /// Brings back the main window if it was closed, or opens another empty one.
    @objc func newWindow(_ sender: Any?) {
        guard mainWindowController?.isOpen == true else {
            showMainWindow()
            return
        }
        let sessionURL = SessionStore.newWindowSessionURL()
        openController(session: SessionStore.load(from: sessionURL), sessionURL: sessionURL)
    }

    /// Opens a window at its last place, or slightly below the frontmost one.
    private func openController(session: SessionLoadResult, sessionURL: URL, folder: URL? = nil) {
        let previous = activeController.flatMap { $0.isOpen ? $0.window : nil }
        let controller = makeController(session: session, sessionURL: sessionURL, folder: folder)
        if session.session.window.frame == nil, let window = controller.window, let previous {
            window.setFrameTopLeftPoint(NSPoint(x: previous.frame.minX + 28, y: previous.frame.maxY - 28))
            window.setFrame(window.constrainFrameRect(window.frame, to: previous.screen), display: false)
        }
        controller.showWindow(nil)
        controller.didFinishLaunching()
        try? controller.flushSession()
    }

    /// From a window, the Settings window or `settings.json`. Whoever has these settings already ignores them.
    func settingsDidChange(_ settings: Settings) {
        settingsController.save(settings)
        controllers.forEach { $0.adopt(settings) }
        settingsWindowController?.update(settings: settings)
    }

    func keepNotes(_ notes: [TabRecord], closed: ClosedTabHistory, mustSave: Bool) throws {
        try mainWindowController?.addNotes(notes, closed: closed, mustSave: mustSave)
    }

    func windowDidClose(_ controller: MainWindowController) {
        guard controller !== mainWindowController else { return }
        // Still inside the window's close.
        DispatchQueue.main.async { self.otherControllers.removeAll { $0 === controller } }
    }

    func noteRecent(_ url: URL) { NSDocumentController.shared.noteNewRecentDocumentURL(url) }

    // MARK: - Renaming and trashing files

    func hasUnsavedChanges(in item: URL) -> Bool {
        controllers.contains { $0.hasUnsavedChanges(in: item) }
    }

    func rename(_ item: URL, to name: String) throws {
        try checkNotInUse(item)
        try DiskFileIO.rename(item, to: name)
        SessionStore.followRename(of: item, to: name)
        controllers.forEach { $0.itemWasRenamed(item, to: name) }
    }

    func moveToTrash(_ items: [URL]) -> [any Error] {
        var trashed: [URL] = []
        var errors: [any Error] = []
        for item in items {
            do {
                try checkNotInUse(item)
                try FileManager.default.trashItem(at: item, resultingItemURL: nil)
                trashed.append(item)
            } catch {
                errors.append(error)
            }
        }
        controllers.forEach { $0.itemsWereTrashed(trashed) }
        return errors
    }

    /// A window can't follow its own folder, and a save in progress would write to the old place.
    private func checkNotInUse(_ item: URL) throws {
        if let folder = otherControllers.lazy.filter(\.isOpen).compactMap(\.folderURL).first(where: { FileIdentity.contains(item, $0) }) {
            throw FileInUseError.openInWindow(folder.lastPathComponent)
        }
        if controllers.contains(where: { $0.isSaving(in: item) }) { throw FileInUseError.saving }
    }

    /// Files inside an open folder open in its window, others in the main one.
    private func open(_ urls: [URL]) {
        var others: [URL] = []
        for url in urls.map(\.followingFolderLink) {
            if let owner = owner(of: url) {
                owner.showWindow(nil)
                owner.openFiles(urls: [url])
            } else {
                others.append(url)
            }
        }
        guard !others.isEmpty else { return }
        if others.contains(where: { !$0.hasDirectoryPath }) { showMainWindow() }
        mainWindowController?.openFiles(urls: others)
    }

    /// The window of the open folder that a file is in.
    private func owner(of url: URL) -> MainWindowController? {
        guard !url.hasDirectoryPath else { return nil }
        return otherControllers.first { controller in
            controller.folderURL.map { FileIdentity.contains($0, url) } == true
        }
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let fileURLs = urls.filter(\.isFileURL)
        guard mainWindowController != nil else {
            pendingOpenURLs.append(contentsOf: fileURLs)
            return
        }
        open(fileURLs)
        NSApp.activate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // The Settings window alone doesn't count.
        if !flag || !controllers.contains(where: \.isOpen) { showMainWindow() }
        return true
    }

    /// Quitting keeps unsaved work in the sessions. It only writes linked documents if Autosave is on.
    private(set) var isQuitting = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !controllers.contains(where: \.hasChangesToAutosave), flushSessions().isEmpty {
            isQuitting = true
            return .terminateNow
        }
        Task {
            // What can't be saved stays in the session.
            for controller in controllers { await controller.autosaveFiles(reportsFailures: false) }
            for (controller, error) in flushSessions() where await !canQuit(without: controller, error: error) {
                return NSApp.reply(toApplicationShouldTerminate: false)
            }
            isQuitting = true
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func flushSessions() -> [(controller: MainWindowController, error: any Error)] {
        controllers.compactMap { controller in
            do { try controller.flushSession() } catch { return (controller, error) }
            return nil
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        for controller in controllers { Task { await controller.autosaveFiles() } }
    }

    private func canQuit(without controller: MainWindowController, error: any Error) async -> Bool {
        let alert = NSAlert(
            "Couldn’t save your session", "\(error.localizedDescription) Recent changes may be lost if you quit.",
            buttons: ["Cancel", "Quit Anyway", "Save a Copy…"]
        )
        alert.buttons[1].hasDestructiveAction = true
        switch alert.runModal() {
        case .alertSecondButtonReturn: return true
        case .alertThirdButtonReturn: return await controller.saveSessionCopy()
        default: return false
        }
    }

    private func showMainWindow() { mainWindowController?.showWindow(nil) }

    private func commandLineURLs() -> [URL] {
        CommandLine.arguments.dropFirst().compactMap { arg in
            guard !arg.hasPrefix("-") else { return nil }
            let url = URL(fileURLWithPath: arg).standardizedFileURL
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
    }

    // MARK: - Menu actions that also reopen a closed window

    private func showActiveWindow() -> MainWindowController? {
        let controller = activeController
        controller?.showWindow(nil)
        return controller
    }

    @objc func newTab(_ sender: Any?) {
        showActiveWindow()?.newTab(sender)
    }

    @objc func openDocument(_ sender: Any?) {
        showActiveWindow()?.openDocument(sender)
    }

    @objc func quickOpen(_ sender: Any?) {
        showActiveWindow()?.toggleQuickOpen()
    }

    @objc func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        if url.hasDirectoryPath { openFolder(url) } else { openFile(url) }
    }

    /// Opens a file in the window of its folder, if that is open, or else in the frontmost one, like Open.
    func openFile(_ url: URL) {
        let controller = owner(of: url) ?? activeController
        controller?.showWindow(nil)
        controller?.openFiles(urls: [url])
    }

    @objc func showDocumentation(_ sender: Any?) {
        showActiveWindow()?.openDocumentation()
    }

    @objc func showSettings(_ sender: Any?) {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(settings: settingsController.settings)
            settingsWindowController?.delegate = self
        }
        settingsWindowController?.showWindow(sender)
    }

    @objc func openSettingsFile(_ sender: Any?) {
        settingsController.createFileIfMissing()
        openFile(settingsController.url)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(showSettings(_:)) { return true }
        return activeController?.window?.attachedSheet == nil
    }
}
