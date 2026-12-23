import Cocoa

enum FileInUseError: LocalizedError {
    case openInWindow(String)
    case saving

    var errorDescription: String? {
        switch self {
        case .openInWindow(let folder): "The folder “\(folder)” is open in another window. Close that window first."
        case .saving: "A file is still being saved. Try again in a moment."
        }
    }
}

/// Asks for the new name of a file or folder. Like in Finder, the name is selected without its extension.
@MainActor
final class RenameAlert: NSObject, NSTextFieldDelegate {
    private let alert = NSAlert()
    private let field: NSTextField
    private let currentName: String
    private let isDirectory: Bool

    /// `name` is the text to start with, `problem` why an earlier attempt failed.
    init(item: URL, isDirectory: Bool, name: String, problem: String?) {
        currentName = item.lastPathComponent
        self.isDirectory = isDirectory
        field = NSTextField(string: name)
        super.init()
        alert.messageText = "Rename “\(currentName)”"
        alert.informativeText = problem ?? ""
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("Name")
        field.delegate = self
        field.sizeToFit()
        field.setFrameSize(NSSize(width: 230, height: field.frame.height))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        updateButton()
    }

    /// The new name, or nil if cancelled.
    func present(for window: NSWindow?) async -> String? {
        alert.layout()
        alert.window.makeFirstResponder(field)
        let stem = isDirectory ? field.stringValue : (field.stringValue as NSString).deletingPathExtension
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
        return await alert.present(for: window) == .alertFirstButtonReturn ? name : nil
    }

    func controlTextDidChange(_ notification: Notification) {
        updateButton()
    }

    /// Pasted text can bring line breaks along.
    private var name: String {
        field.stringValue.components(separatedBy: .newlines).joined()
    }

    private func updateButton() {
        alert.buttons[0].isEnabled = !name.allSatisfy(\.isWhitespace) && name != currentName
    }
}
