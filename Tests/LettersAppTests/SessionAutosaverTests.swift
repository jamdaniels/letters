import Foundation
import LettersCore
import Testing
@testable import Letters

@MainActor
struct SessionAutosaverTests {
    private func withTempDir(_ body: (URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "letters-autosaver-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await body(dir)
    }

    @Test func debouncedSaveAndFlushWriteTheLatestState() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "session.json")
            var note = "first"
            let autosaver = SessionAutosaver(url: url, debounce: .milliseconds(20)) {
                SessionData(tabs: [PersistedTab(content: note)])
            }

            autosaver.schedule()
            note = "second"
            autosaver.schedule()
            await eventually { FileManager.default.fileExists(atPath: url.path) }
            #expect(SessionStore.load(from: url).session.tabs.first?.content == "second")

            note = "quit"
            autosaver.schedule()
            try autosaver.flush()
            #expect(SessionStore.load(from: url).session.tabs.first?.content == "quit")
        }
    }

    @Test func continuousEditsCannotPostponeSavingForever() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "session.json")
            let autosaver = SessionAutosaver(url: url, debounce: .seconds(60), maxDelay: .milliseconds(200)) { SessionData() }
            for _ in 0..<50 {
                autosaver.schedule()
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test func failuresAreReportedOnceUntilASaveSucceeds() async throws {
        try await withTempDir { dir in
            let blocker = dir.appending(path: "blocker")
            try Data().write(to: blocker)
            let autosaver = SessionAutosaver(url: blocker.appending(path: "session.json")) { SessionData() }
            var reports = 0
            autosaver.onFailure = { _ in reports += 1 }

            autosaver.saveNow()
            autosaver.saveNow()
            await eventually { reports > 0 }
            try? await Task.sleep(for: .milliseconds(50))
            #expect(reports == 1)
            #expect(throws: (any Error).self) { try autosaver.flush() }

            // A successful save starts a new failure streak.
            try FileManager.default.removeItem(at: blocker)
            try autosaver.flush()
            try FileManager.default.removeItem(at: blocker)
            try Data().write(to: blocker)
            autosaver.saveNow()
            await eventually { reports > 1 }
            #expect(reports == 2)
        }
    }

    @Test func disabledAutosaverNeverWrites() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "session.json")
            let autosaver = SessionAutosaver(url: url, isEnabled: false, debounce: .zero) { SessionData() }
            autosaver.schedule()
            autosaver.saveNow()
            try? await Task.sleep(for: .milliseconds(50))
            #expect(!FileManager.default.fileExists(atPath: url.path))
            #expect(throws: SessionSavingDisabledError.self) { try autosaver.flush() }
        }
    }
}
