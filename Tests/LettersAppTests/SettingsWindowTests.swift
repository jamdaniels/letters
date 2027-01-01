import Cocoa
import LettersCore
import Testing
@testable import Letters

@MainActor
@Suite(.serialized)
final class SettingsWindowTests {
    private final class Recorder: SettingsWindowDelegate {
        var changes: [Settings] = []
        func settingsDidChange(_ newSettings: Settings) { changes.append(newSettings) }
    }

    private let controller: SettingsWindowController
    private let recorder = Recorder()

    init() {
        _ = NSApplication.shared
        controller = SettingsWindowController(settings: Settings())
        controller.delegate = recorder
        controller.window?.alphaValue = 0
        controller.showWindow(nil)
    }

    isolated deinit {
        controller.window?.orderOut(nil)
    }

    @Test func resizesForCustomFontHintKeepingTopLeftAnchored() async throws {
        let window = try #require(controller.window)
        #expect(await eventually { window.frame.height > 300 })
        let baseFrame = window.frame

        controller.update(settings: Settings(customFont: "DefinitelyMissingFontXYZ"))
        #expect(await eventually { window.frame.height > baseFrame.height })
        #expect(window.frame.minX == baseFrame.minX)
        #expect(window.frame.maxY == baseFrame.maxY)

        controller.update(settings: Settings(customFont: ""))
        #expect(await eventually { abs(window.frame.height - baseFrame.height) < 1 })
        #expect(window.frame.minX == baseFrame.minX)
        #expect(window.frame.maxY == baseFrame.maxY)
    }

    @Test func syncsControlsBidirectionally() {
        controller.model.change { $0.fontSize += 1 }
        #expect(recorder.changes.last?.fontSize == LettersDefaults.fontSize + 1)

        controller.update(settings: Settings(fontSize: 21, customFont: "Menlo"))
        #expect(controller.model.settings.fontSize == 21)
        #expect(controller.model.customFontDraft == "Menlo")
        #expect(controller.model.customFontHint == "Using Menlo")
    }

    @Test func closeTabClosesSettingsWindowAndUpdatesMenuTitle() throws {
        let window = try #require(controller.window)
        let item = NSMenuItem(title: "Close Tab", action: #selector(MainWindowController.closeTab(_:)), keyEquivalent: "w")
        #expect(controller.validateMenuItem(item))
        #expect(item.title == "Close")

        controller.closeTab(nil)
        #expect(!window.isVisible)
    }
}
