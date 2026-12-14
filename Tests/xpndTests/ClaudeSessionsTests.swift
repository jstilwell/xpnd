import Foundation
import Testing
@testable import xpnd

/// Fixtures are made up: never a real session file.
struct ClaudeSessionsTests {
    let root: URL
    let folder = "/Users/a/code/x.y"

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "claude-sessions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var projects: URL { ClaudeSessions.projectFolder(for: folder, root: root) }

    private static let userLine = #"{"type":"user","message":{"role":"user","content":"hi"}}"#

    private static func titleLine(_ title: String) -> String { #"{"type":"ai-title","aiTitle":"\#(title)","sessionId":"x"}"# }

    @discardableResult
    private func session(_ lines: [String], id: UUID = UUID(), modified: Date = .now) throws -> UUID {
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let url = projects.appending(path: "\(id.uuidString.lowercased()).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return id
    }

    private func list(alive: @escaping (pid_t) -> Bool = { _ in false }) -> [PastSession] {
        ClaudeSessions.list(folder: folder, root: root, isAlive: alive)
    }

    @Test func encodesPath() {
        #expect(ClaudeSessions.projectFolder(for: "/Users/a/code/x.y", root: root).lastPathComponent == "-Users-a-code-x-y")
    }

    @Test func encodesNonASCII() {
        #expect(ClaudeSessions.projectFolder(for: "/tmp/é", root: root).lastPathComponent == "-tmp--")
        #expect(ClaudeSessions.projectFolder(for: "/tmp/😀", root: root).lastPathComponent == "-tmp---")
    }

    @Test func listsNewestFirstWithTitles() throws {
        try session([Self.userLine, Self.titleLine("Old")], modified: .now - 3600)
        try session([Self.userLine, Self.titleLine("New")], modified: .now - 60)
        #expect(list().map(\.title) == ["New", "Old"])
    }

    @Test func titleIsNewest() {
        let data = Data((Self.titleLine("First") + "\n" + Self.titleLine("Second") + "\n").utf8)
        #expect(ClaudeSessions.title(inTail: data) == "Second")
    }

    @Test func titleSkipsPartialLastLine() {
        let data = Data((Self.titleLine("Whole") + "\n" + #"{"type":"ai-title","aiTi"#).utf8)
        #expect(ClaudeSessions.title(inTail: data) == "Whole")
    }

    @Test func untitledWhenNone() throws {
        try session([Self.userLine])
        #expect(list().map(\.title) == [nil])
    }

    @Test func skipsSessionsWithoutUserMessage() throws {
        try session([Self.titleLine("Empty")])
        #expect(list().isEmpty)
    }

    @Test func ignoresNonUUIDNames() throws {
        try session([Self.userLine])
        try Data((Self.userLine + "\n").utf8).write(to: projects.appending(path: "notes.jsonl"))
        try Data((Self.userLine + "\n").utf8).write(to: projects.appending(path: "\(UUID().uuidString).txt"))
        #expect(list().count == 1)
    }

    @Test func missingFolderIsEmpty() {
        #expect(list().isEmpty)
        #expect(ClaudeSessions.list(folder: folder, root: root.appending(path: "nope"), isAlive: { _ in true }).isEmpty)
    }

    private func running(_ id: UUID, pid: Int) throws {
        let sessions = root.appending(path: "sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let json = #"{"pid":\#(pid),"sessionId":"\#(id.uuidString.lowercased())","cwd":"\#(folder)"}"#
        try Data(json.utf8).write(to: sessions.appending(path: "\(pid).json"))
    }

    @Test func openSessionIsMarked() throws {
        let id = try session([Self.userLine])
        try running(id, pid: 123)
        #expect(list(alive: { $0 == 123 }).map(\.isOpen) == [true])
    }

    @Test func deadPidIsNotOpen() throws {
        let id = try session([Self.userLine])
        try running(id, pid: 123)
        #expect(list().map(\.isOpen) == [false])
    }

    @Test func malformedSessionsFileMarksNothing() throws {
        try session([Self.userLine])
        let sessions = root.appending(path: "sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: sessions.appending(path: "9.json"))
        #expect(list(alive: { _ in true }).map(\.isOpen) == [false])
    }

    @Test func trashMovesFileAndFolder() throws {
        let id = try session([Self.userLine])
        let other = try session([Self.userLine])
        let name = id.uuidString.lowercased()
        try FileManager.default.createDirectory(at: projects.appending(path: name), withIntermediateDirectories: true)
        var trashed: [String] = []
        try ClaudeSessions.trash([id], folder: folder, root: root, isAlive: { _ in false }) { trashed.append($0.lastPathComponent) }
        #expect(trashed.sorted() == [name, "\(name).jsonl"])
        trashed = []
        try ClaudeSessions.trash([other], folder: folder, root: root, isAlive: { _ in false }) { trashed.append($0.lastPathComponent) }
        #expect(trashed == ["\(other.uuidString.lowercased()).jsonl"])
    }

    @Test func trashOfMissingFileDoesNothing() throws {
        var trashed: [URL] = []
        try ClaudeSessions.trash([UUID()], folder: folder, root: root, isAlive: { _ in false }) { trashed.append($0) }
        #expect(trashed.isEmpty)
    }

    @Test func trashRefusesASessionOpenedSinceTheList() throws {
        let id = try session([Self.userLine])
        #expect(list().map(\.isOpen) == [false])
        try running(id, pid: 5)
        var trashed: [URL] = []
        try ClaudeSessions.trash([id], folder: folder, root: root, isAlive: { $0 == 5 }) { trashed.append($0) }
        #expect(trashed.isEmpty)
    }

    @Test func trashSkipsSymlinks() throws {
        let id = UUID()
        let name = id.uuidString.lowercased()
        let elsewhere = root.appending(path: "elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data((Self.userLine + "\n").utf8).write(to: elsewhere.appending(path: "file.jsonl"))
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: projects.appending(path: "\(name).jsonl"),
                                                   withDestinationURL: elsewhere.appending(path: "file.jsonl"))
        try FileManager.default.createSymbolicLink(at: projects.appending(path: name), withDestinationURL: elsewhere)
        var trashed: [URL] = []
        try ClaudeSessions.trash([id], folder: folder, root: root, isAlive: { _ in false }) { trashed.append($0) }
        #expect(trashed.isEmpty)
        #expect(list().isEmpty)
    }

    /// Clear All passes what the panel listed as closed; one opened since is still spared.
    @Test func trashingSeveralSparesOneOpenedSince() throws {
        let open = try session([Self.userLine])
        let a = try session([Self.userLine])
        let b = try session([Self.userLine])
        try running(open, pid: 7)
        var trashed: [String] = []
        try ClaudeSessions.trash([open, a, b], folder: folder, root: root, isAlive: { $0 == 7 }) { trashed.append($0.lastPathComponent) }
        #expect(Set(trashed) == Set([a, b].map { "\($0.uuidString.lowercased()).jsonl" }))
    }

    @Test func commands() {
        let id = UUID()
        #expect(ClaudeSessions.command(resuming: nil) == "claude --continue")
        #expect(ClaudeSessions.command(resuming: id) == "claude --resume " + id.uuidString.lowercased())
    }
}
