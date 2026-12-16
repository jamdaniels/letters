import Cocoa

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var core: CoreBridge?
    private var mainWindowController: MainWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make(appDelegate: self)

        let bridge = CoreBridge()
        self.core = bridge

        let controller = MainWindowController(core: bridge)
        self.mainWindowController = controller
        showMainWindow()
        NSApp.activate()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        core?.flushSaveSync()
    }

    @discardableResult
    private func showMainWindow() -> MainWindowController? {
        mainWindowController?.showWindow(nil)
        return mainWindowController
    }

    @objc func newTab(_ sender: Any?) {
        showMainWindow()?.newTab(sender)
    }

    @objc func showSettings(_ sender: Any?) {
        showMainWindow()?.toggleSettings(sender)
    }
}
