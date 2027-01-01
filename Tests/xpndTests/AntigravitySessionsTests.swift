import Darwin
import Foundation
import SQLite3
import Testing
@testable import xpnd

/// Fixtures are made up: never a real session file.
struct AntigravitySessionsTests {
    let root: URL
    let folder = "/Users/a/code/my project"

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "agy-sessions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func createDB() throws -> OpaquePointer {
        let url = root.appending(path: "conversation_summaries.db", directoryHint: .notDirectory)
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw NSError(domain: "SQLite", code: 1)
        }
        let schema = """
            CREATE TABLE IF NOT EXISTS conversation_summaries (
                conversation_id text PRIMARY KEY,
                title text NOT NULL DEFAULT "",
                step_count integer NOT NULL DEFAULT 0,
                last_modified_time datetime NOT NULL,
                workspace_uris text NOT NULL,
                non_top_level numeric NOT NULL DEFAULT false
            );
            """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw NSError(domain: "SQLite", code: 2)
        }
        return db
    }

    @discardableResult
    private func addSession(
        id: UUID = UUID(),
        rawID: String? = nil,
        title: String = "",
        stepCount: Int = 4,
        modified: String = "2027-01-01 14:06:27.678066+00:00",
        workspaceURIs: [String]? = nil,
        nonTopLevel: Int = 0,
        createConversationFile: Bool = true,
        annotation: String? = nil
    ) throws -> UUID {
        let db = try createDB()
        defer { sqlite3_close(db) }
        let uris = workspaceURIs ?? [URL(filePath: folder).absoluteString]
        let urisJSON = String(decoding: try JSONSerialization.data(withJSONObject: uris), as: UTF8.self)
        let sql = """
            INSERT INTO conversation_summaries
            (conversation_id, title, step_count, last_modified_time, workspace_uris, non_top_level)
            VALUES (?, ?, ?, ?, ?, ?);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw NSError(domain: "SQLite", code: 3)
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let idString = rawID ?? id.uuidString.lowercased()
        sqlite3_bind_text(stmt, 1, idString, -1, transient)
        sqlite3_bind_text(stmt, 2, title, -1, transient)
        sqlite3_bind_int(stmt, 3, Int32(stepCount))
        sqlite3_bind_text(stmt, 4, modified, -1, transient)
        sqlite3_bind_text(stmt, 5, urisJSON, -1, transient)
        sqlite3_bind_int(stmt, 6, Int32(nonTopLevel))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw NSError(domain: "SQLite", code: 4)
        }

        if createConversationFile {
            let dir = root.appending(path: "conversations", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("sqlite".utf8).write(to: dir.appending(path: "\(idString).db", directoryHint: .notDirectory))
        }
        if let annotation {
            let dir = root.appending(path: "annotations", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(annotation.utf8).write(to: dir.appending(path: "\(idString).pbtxt", directoryHint: .notDirectory))
        }
        return id
    }

    private func list(folder: String? = nil, open: Set<UUID> = []) -> [PastSession] {
        AntigravitySessions.list(folder: folder ?? self.folder, root: root, isOpen: { _, id in open.contains(id) })
    }

    @Test func listsNewestFirstWithTitles() throws {
        try addSession(title: "Old", modified: "2027-01-01 10:00:00+00:00")
        try addSession(title: "New", modified: "2027-01-01 14:06:27.678066+00:00")
        let sessions = list()
        #expect(sessions.map(\.title) == ["New", "Old"])
        #expect(sessions.allSatisfy { $0.agent == .agy })
    }

    @Test func matchesWorkspaceURIsWithSpacesTrailingSlashesAndMultipleDirs() throws {
        let other = "/Users/a/code/other"
        try addSession(title: "Primary", workspaceURIs: ["file:///Users/a/code/my%20project/"])
        try addSession(title: "Secondary", workspaceURIs: ["file:///Users/a/code/other", "file:///Users/a/code/my%20project"])
        try addSession(title: "Unrelated", workspaceURIs: ["file:///Users/a/code/other"])
        #expect(Set(list().compactMap(\.title)) == ["Primary", "Secondary"])
        #expect(Set(list(folder: other).compactMap(\.title)) == ["Secondary", "Unrelated"])
    }

    @Test func skipsEmptySubagentMissingFileAndNonUUIDRows() throws {
        let valid = try addSession(title: "Valid")
        try addSession(title: "Zero steps", stepCount: 0)
        try addSession(title: "Subagent", nonTopLevel: 1)
        try addSession(title: "No db file", createConversationFile: false)
        try addSession(rawID: "not-a-uuid", title: "Bad id")
        #expect(list().map(\.id) == [valid])
    }

    @Test func skipsArchivedAnnotationsWithoutTrippingOnTitleText() throws {
        let kept = try addSession(title: #"Mentions archived:true"#, annotation: #"title:"say \"archived:true\"""#)
        try addSession(title: "Archived", annotation: "title:\"Old\" archived:true")
        try addSession(title: "Archived spaced", annotation: "title: \"Old\"\narchived: true\n")
        #expect(list().map(\.id) == [kept])
    }

    @Test func untitledWhenTitleEmpty() throws {
        try addSession(title: "   ")
        #expect(list().map(\.title) == [nil])
    }

    @Test func missingOrMalformedDBIsEmpty() throws {
        #expect(list().isEmpty)
        try Data("not sqlite".utf8).write(to: root.appending(path: "conversation_summaries.db"))
        #expect(list().isEmpty)
    }

    @Test func parsesGoAndISO8601Timestamps() {
        let micro = AntigravitySessions.parseDate("2027-01-01 14:06:27.678066+00:00")
        let nano = AntigravitySessions.parseDate("2027-01-01 14:06:27.678999123+00:00")
        let whole = AntigravitySessions.parseDate("2027-01-01 14:06:27+00:00")
        let zulu = AntigravitySessions.parseDate("2027-01-01T14:06:27Z")
        let offset = AntigravitySessions.parseDate("2027-01-01 09:06:27-05:00")
        #expect(micro != nil && nano != nil && whole != nil)
        #expect(whole == zulu)
        #expect(whole == offset)
        #expect(micro == nano)
        #expect(AntigravitySessions.parseDate("not a date") == nil)
    }

    @Test func openSessionIsMarkedAndFlockDetectsExclusiveLock() throws {
        let id = try addSession(title: "Live")
        let presence = root.appending(path: "presence", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: presence, withIntermediateDirectories: true)
        let lockURL = presence.appending(path: "\(id.uuidString.lowercased()).lock", directoryHint: .notDirectory)
        try Data().write(to: lockURL)

        // Unlocked lock file is not open.
        #expect(!AntigravitySessions.isLocked(lockURL))
        #expect(AntigravitySessions.list(folder: folder, root: root).map(\.isOpen) == [false])

        // Holding an exclusive flock marks the session open.
        let fd = open(lockURL.path, O_RDWR)
        #expect(fd >= 0)
        defer { close(fd) }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        #expect(AntigravitySessions.isLocked(lockURL))
        #expect(AntigravitySessions.list(folder: folder, root: root).map(\.isOpen) == [true])

        // Releasing the flock marks it closed again.
        #expect(flock(fd, LOCK_UN) == 0)
        #expect(!AntigravitySessions.isLocked(lockURL))
    }

    @Test func trashMovesSessionFilesAndBrainDirectory() throws {
        let id = try addSession(title: "Done", annotation: #"title:"Done""#)
        let name = id.uuidString.lowercased()
        let conversations = root.appending(path: "conversations", directoryHint: .isDirectory)
        try Data("wal".utf8).write(to: conversations.appending(path: "\(name).db-wal"))
        let brain = root.appending(path: "brain", directoryHint: .isDirectory).appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: brain, withIntermediateDirectories: true)
        let presence = root.appending(path: "presence", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: presence, withIntermediateDirectories: true)
        try Data().write(to: presence.appending(path: "\(name).lock"))

        var trashed: [String] = []
        try AntigravitySessions.trash([id], root: root, isOpen: { _, _ in false }) {
            trashed.append($0.lastPathComponent)
            try FileManager.default.removeItem(at: $0)
        }
        #expect(Set(trashed) == ["\(name).db", "\(name).db-wal", "\(name).pbtxt", "\(name).lock", name])
        // Summary row still exists, but without conversations/<id>.db the session is no longer listed.
        #expect(list().isEmpty)
    }

    @Test func trashRefusesOpenSessionAndSkipsSymlinks() throws {
        let openID = try addSession(title: "Open")
        var trashed: [URL] = []
        try AntigravitySessions.trash([openID], root: root, isOpen: { _, id in id == openID }) { trashed.append($0) }
        #expect(trashed.isEmpty)

        // Symlinked conversation file and brain folder are skipped by both list and trash.
        let symID = UUID()
        let symName = symID.uuidString.lowercased()
        try addSession(id: symID, title: "Sym", createConversationFile: false)
        let elsewhere = root.appending(path: "elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: elsewhere.appending(path: "real.db"))
        let conversations = root.appending(path: "conversations", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: conversations.appending(path: "\(symName).db"),
                                                   withDestinationURL: elsewhere.appending(path: "real.db"))
        let brain = root.appending(path: "brain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: brain, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: brain.appending(path: symName), withDestinationURL: elsewhere)

        #expect(list().map(\.id) == [openID])
        try AntigravitySessions.trash([symID], root: root, isOpen: { _, _ in false }) { trashed.append($0) }
        #expect(trashed.isEmpty)
    }

    @Test func commands() {
        let id = UUID()
        #expect(AntigravitySessions.command(resuming: nil) == "agy --continue")
        #expect(AntigravitySessions.command(resuming: id) == "agy --resume " + id.uuidString.lowercased())
    }
}
