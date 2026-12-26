import Cocoa

if CommandLine.arguments.dropFirst().first == DiagramHelper.argument { DiagramHelper.run() }
PreviewExtension.runIfNeeded()

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
