import Cocoa

/// Minimal native menu bar for Letters Core.
@MainActor
enum MainMenu {
    static func make(appDelegate: AppDelegate) -> NSMenu {
        let main = NSMenu()

        let app = main.addSubmenu("Letters Core")
        app.add("Settings…", #selector(AppDelegate.showSettings(_:)), ",", target: appDelegate)
        app.addItem(.separator())
        app.add("Hide Letters Core", #selector(NSApplication.hide(_:)), "h")
        app.add("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        app.add("Show All", #selector(NSApplication.unhideAllApplications(_:)))
        app.addItem(.separator())
        app.add("Quit Letters Core", #selector(NSApplication.terminate(_:)), "q")

        let file = main.addSubmenu("File")
        file.add("New Tab", #selector(AppDelegate.newTab(_:)), "t", target: appDelegate)
        file.add("Close Tab", #selector(MainWindowController.closeTab(_:)), "w")

        let edit = main.addSubmenu("Edit")
        edit.add("Undo", Selector(("undo:")), "z")
        edit.add("Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        edit.add("Cut", #selector(NSText.cut(_:)), "x")
        edit.add("Copy", #selector(NSText.copy(_:)), "c")
        edit.add("Paste", #selector(NSText.paste(_:)), "v")
        edit.add("Select All", #selector(NSText.selectAll(_:)), "a")

        let view = main.addSubmenu("View")
        view.add("Zoom In", #selector(MainWindowController.zoomIn(_:)), "+")
        view.add("Zoom In", #selector(MainWindowController.zoomIn(_:)), "=", hidden: true)
        view.add("Zoom Out", #selector(MainWindowController.zoomOut(_:)), "-")
        view.add("Actual Size", #selector(MainWindowController.zoomReset(_:)), "0")
        for number in 1...9 {
            let title = number == 9 ? "Select Last Tab" : "Select Tab \(number)"
            view.add(title, #selector(MainWindowController.selectTabByNumber(_:)), "\(number)", hidden: true).tag = number
        }

        return main
    }
}

private extension NSMenu {
    func addSubmenu(_ title: String) -> NSMenu {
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
