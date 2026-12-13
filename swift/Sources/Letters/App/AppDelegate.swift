import Cocoa
import LettersCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var mainWindowController: MainWindowController?
    private var pendingOpenURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make(appDelegate: self)

        let controller = MainWindowController()
        mainWindowController = controller
        showMainWindow()
        controller.didFinishLaunching()

        let urls = pendingOpenURLs + commandLineFileURLs()
        pendingOpenURLs.removeAll()
        controller.openFiles(urls: urls)
        NSApp.activate()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let fileURLs = urls.filter(\.isFileURL)
        guard let controller = mainWindowController else {
            pendingOpenURLs.append(contentsOf: fileURLs)
            return
        }
        showMainWindow()
        controller.openFiles(urls: fileURLs)
        NSApp.activate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow() }
        return true
    }

    /// Quitting keeps unsaved work in the session and never writes linked documents.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        do {
            try mainWindowController?.flushSession()
            return .terminateNow
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Couldn’t save your session"
            alert.informativeText = "\(error.localizedDescription) Recent changes may be lost if you quit."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
            alert.addButton(withTitle: "Save a Copy…")
            switch alert.runModal() {
            case .alertSecondButtonReturn:
                return .terminateNow
            case .alertThirdButtonReturn:
                Task { NSApp.reply(toApplicationShouldTerminate: await mainWindowController?.saveSessionCopy() == true) }
                return .terminateLater
            default:
                return .terminateCancel
            }
        }
    }

    @discardableResult
    private func showMainWindow() -> MainWindowController? {
        mainWindowController?.showWindow(nil)
        return mainWindowController
    }

    private func commandLineFileURLs() -> [URL] {
        var urls: [URL] = []
        var skipNext = false
        for arg in CommandLine.arguments.dropFirst() {
            if skipNext {
                skipNext = false
            } else if arg.hasPrefix("-") {
                skipNext = arg == "-NSDocumentRevisionsDebugMode" || arg == "-AppleLanguages"
            } else {
                let url = URL(fileURLWithPath: arg).standardizedFileURL
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                    urls.append(url)
                }
            }
        }
        return urls
    }

    // MARK: - Menu actions that also reopen a closed window

    @objc func newTab(_ sender: Any?) {
        showMainWindow()?.newTab(sender)
    }

    @objc func openDocument(_ sender: Any?) {
        showMainWindow()?.openDocument(sender)
    }

    @objc func showSettings(_ sender: Any?) {
        showMainWindow()?.toggleSettings()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        mainWindowController?.window?.attachedSheet == nil
    }
}
