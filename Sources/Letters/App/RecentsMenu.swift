import Cocoa
import LettersCore

/// File > Open Recent. The system keeps the list, which also appears in the Dock menu: it follows items that are renamed
/// or moved, drops deleted ones and has the length chosen in System Settings. AppKit fills this menu itself only in apps
/// whose menus come from a nib.
@MainActor
final class RecentsMenu: NSObject, NSMenuDelegate {
    private let target: AppDelegate

    init(target: AppDelegate) {
        self.target = target
    }

    static func note(_ url: URL) {
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    /// The last opened files and folders first, without those in the Trash.
    static var urls: [URL] {
        let trash = FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
        return NSDocumentController.shared.recentDocumentURLs.filter { url in
            trash.map { FileIdentity.contains($0, url) } != true
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu, with: Self.urls) }

    func fill(_ menu: NSMenu, with urls: [URL]) {
        menu.removeAllItems()
        let names = Dictionary(grouping: urls, by: \.lastPathComponent)
        for url in urls {
            let name = url.lastPathComponent
            // The folder tells items of the same name apart.
            let isUnique = names[name]?.count == 1
            let title = isUnique ? name : "\(name) — \(url.deletingLastPathComponent().lastPathComponent)"
            let item = menu.addItem(withTitle: title, action: #selector(AppDelegate.openRecent(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = url
            item.toolTip = (url.path as NSString).abbreviatingWithTildeInPath
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        let clear = menu.addItem(withTitle: "Clear Menu", action: #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: "")
        clear.target = NSDocumentController.shared
    }

    /// Without this, every shortcut would look up the recent items.
    func menuHasKeyEquivalent(
        _ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>
    ) -> Bool {
        false
    }
}
