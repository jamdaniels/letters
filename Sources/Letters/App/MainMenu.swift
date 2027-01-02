import Cocoa
import LettersCore

/// Main menu. Window commands have no target and travel the responder chain to `MainWindowController`;
/// New Tab, Open and Settings target the app delegate so they also work while the window is closed.
@MainActor
enum MainMenu {
    static func make(appDelegate: AppDelegate) -> NSMenu {
        let main = NSMenu()

        let app = main.addSubmenu(AppIdentity.name)
        app.add("About \(AppIdentity.name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        if let updates = Updater.shared.makeMenuItem() { app.addItem(updates) }
        app.addItem(.separator())
        app.add("Settings…", #selector(AppDelegate.showSettings(_:)), ",", target: appDelegate)
        app.add("Open Settings File", #selector(AppDelegate.openSettingsFile(_:)), target: appDelegate)
        app.addItem(.separator())
        NSApp.servicesMenu = app.addSubmenu("Services")
        app.addItem(.separator())
        app.add("Hide \(AppIdentity.name)", #selector(NSApplication.hide(_:)), "h")
        app.add("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        app.add("Show All", #selector(NSApplication.unhideAllApplications(_:)))
        app.addItem(.separator())
        app.add("Quit \(AppIdentity.name)", #selector(NSApplication.terminate(_:)), "q")

        let file = main.addSubmenu("File")
        file.add("New Window", #selector(AppDelegate.newWindow(_:)), "n", target: appDelegate)
        file.add("New Tab", #selector(AppDelegate.newTab(_:)), "t", target: appDelegate)
        file.add("Open…", #selector(AppDelegate.openDocument(_:)), "o", target: appDelegate)
        file.add("Quick Open…", #selector(AppDelegate.quickOpen(_:)), "p", target: appDelegate)
        file.addSubmenu("Open Recent").delegate = appDelegate.recentsMenu
        file.add("Reopen Closed Tab", #selector(MainWindowController.reopenClosedTab(_:)), "t", [.command, .shift])
        file.addItem(.separator())
        file.add("Save", #selector(MainWindowController.saveDocument(_:)), "s")
        file.add("Save As…", #selector(MainWindowController.saveDocumentAs(_:)), "s", [.command, .shift])
        file.add("Show in Finder", #selector(MainWindowController.showInFinder(_:)))
        file.addItem(.separator())
        file.add("Close Tab", #selector(MainWindowController.closeTab(_:)), "w")
        file.add("Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift])

        let edit = main.addSubmenu("Edit")
        edit.add("Undo", Selector(("undo:")), "z")
        edit.add("Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        edit.add("Cut", #selector(NSText.cut(_:)), "x")
        edit.add("Copy", #selector(NSText.copy(_:)), "c")
        edit.add("Copy All", #selector(MainWindowController.copyAll(_:)), "c", [.command, .shift])
        edit.add("Paste", #selector(NSText.paste(_:)), "v")
        edit.add("Select All", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        edit.add("Find…", #selector(MainWindowController.toggleFindBar(_:)), "f")
        edit.add("Find Next", #selector(MainWindowController.findNextMatch(_:)), "g")
        edit.add("Find Previous", #selector(MainWindowController.findPreviousMatch(_:)), "g", [.command, .shift])

        let format = main.addSubmenu("Format")
        format.add("Bold", #selector(LettersTextView.toggleBold(_:)), "b")
        format.add("Italic", #selector(LettersTextView.toggleItalic(_:)), "i")
        format.add("Link", #selector(LettersTextView.toggleLink(_:)), "k")

        let view = main.addSubmenu("View")
        view.add("Show Sidebar", #selector(MainWindowController.toggleFileSidebar(_:)), "b", [.command, .shift])
        view.add("Edit File", #selector(MainWindowController.toggleReading(_:)), "e")
        view.addItem(.separator())
        view.add("Increase Font Size", #selector(MainWindowController.increaseTextSize(_:)), "+")
        view.add("Increase Font Size", #selector(MainWindowController.increaseTextSize(_:)), "=", hidden: true)
        view.add("Decrease Font Size", #selector(MainWindowController.decreaseTextSize(_:)), "-")
        view.add("Reset Font Size", #selector(MainWindowController.resetTextSize(_:)), "0")
        view.addItem(.separator())
        view.add("Toggle Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let window = main.addSubmenu("Window")
        window.add("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        window.add("Zoom", #selector(NSWindow.performZoom(_:)))
        window.addItem(.separator())
        window.add("Show Next Tab", #selector(MainWindowController.showNextTab(_:)), "\t", .control)
        // Shift+Tab arrives as a back-tab character, so a "\t" equivalent would never match.
        window.add("Show Previous Tab", #selector(MainWindowController.showPreviousTab(_:)), "\u{19}", [.control, .shift])
        for number in 1...9 {
            let title = number == 9 ? "Select Last Tab" : "Select Tab \(number)"
            window.add(title, #selector(MainWindowController.selectTabByNumber(_:)), "\(number)", hidden: true).tag = number
        }
        window.addItem(.separator())
        window.add("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        NSApp.windowsMenu = window

        let help = main.addSubmenu("Help")
        help.add("\(AppIdentity.name) Documentation", #selector(AppDelegate.showDocumentation(_:)), target: appDelegate)
        NSApp.helpMenu = help

        return main
    }
}

extension NSMenu {
    fileprivate func addSubmenu(_ title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
        return menu
    }

    @discardableResult
    func add(
        _ title: String,
        _ action: Selector,
        _ key: String = "",
        _ modifiers: NSEvent.ModifierFlags = .command,
        target: AnyObject? = nil,
        hidden: Bool = false
    ) -> NSMenuItem {
        let item = addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target
        item.isHidden = hidden
        item.allowsKeyEquivalentWhenHidden = hidden
        return item
    }
}
