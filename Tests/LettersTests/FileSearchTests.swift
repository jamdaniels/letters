import Foundation
import Testing
@testable import LettersCore

private func file(_ path: String) -> SearchableFile {
    FileSearch.file(URL(fileURLWithPath: "/root/" + path), folder: URL(fileURLWithPath: "/root", isDirectory: true))
}

private func names(_ query: String, recent: [String] = [], _ paths: [String]) -> [String] {
    FileSearch.search(query, recent: recent.map(file), files: paths.map(file)).map { String($0.file.url.path.dropFirst(6)) }
}

@Test func searchFindsNamesWithGaps() {
    #expect(names("evfo", ["every-format.md", "event.md", "fover.md"]) == ["every-format.md"])
    #expect(names("EVERY md", ["every-format.md"]) == ["every-format.md"])
    #expect(names("resume", ["Résumé.txt"]) == ["Résumé.txt"])
    // Only names, not folders.
    #expect(names("notes", ["notes/a.md"]) == [])
    #expect(names(" ", ["a.md"]) == [])
}

@Test func searchPutsTheBestMatchesFirst() {
    #expect(names("read", ["spreadsheet.csv", "a-read.md", "README.md"]) == ["README.md", "a-read.md", "spreadsheet.csv"])
    #expect(names("mwc", ["mwac.txt", "MainWindowController.swift"]).first == "MainWindowController.swift")
    #expect(names("readme", ["a/b/README.md", "z/README.md", "README.md"]) == ["README.md", "z/README.md", "a/b/README.md"])
    // Recent files aren't listed twice.
    #expect(names("readme", recent: ["a/b/README.md"], ["README.md", "a/b/README.md"]) == ["a/b/README.md", "README.md"])
}

@Test func searchMarksWhatItFound() {
    #expect(FileSearch.search("evfo", recent: [file("every-format.md")], files: []).first?.positions == [0, 1, 6, 7])
    #expect(FileSearch.search("mwc", recent: [file("MainWindowController.swift")], files: []).first?.positions == [0, 4, 10])
}

@Test func filesShowWhereTheyAre() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "letters-search-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    let deep = folder.appending(path: "a/b", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
    for url in [folder.appending(path: "one.md"), deep.appending(path: "two ü.md"), folder.appending(path: ".hidden"), folder.appending(path: "film.mov")] {
        try Data().write(to: url)
    }
    try FileManager.default.createSymbolicLink(at: folder.appending(path: "link.md"), withDestinationURL: folder.appending(path: "one.md"))
    try FileManager.default.createSymbolicLink(at: folder.appending(path: "loop"), withDestinationURL: folder)
    let files = FileSearch.files(in: folder) { !$0.hasSuffix(".mov") }.sorted { $0.name < $1.name }
    #expect(files.map(\.name) == ["link.md", "one.md", "two ü.md"])
    #expect(files.map(\.location) == [folder.lastPathComponent, folder.lastPathComponent, "a/b"])
    #expect(files[1].url.path == folder.path + "/one.md")
    // The same file, however it was found.
    #expect(FileSearch.file(files[2].url.resolvingSymlinksInPath(), folder: folder) == files[2])
    #expect(FileSearch.file(files[1].url, folder: deep).location.hasSuffix(folder.lastPathComponent))
}
