import Darwin
import Foundation
import SQLite3

/// Google Antigravity CLI's saved sessions for a folder (read from its private format, checked against 1.6.7):
/// `~/.gemini/antigravity-cli/conversation_summaries.db` (SQLite, WAL mode) holds `conversation_summaries` with
/// `conversation_id`, `title`, `step_count`, `last_modified_time`, `workspace_uris` (JSON array of `file://` URLs),
/// and `non_top_level`. Each session's data lives in `conversations/<uuid>.db`, with optional `brain/<uuid>/`,
/// `annotations/<uuid>.pbtxt`, and `presence/<uuid>.lock` (held with an exclusive `flock` while open in `agy`).
/// Anything missing or unreadable is skipped, never an error. Nothing read here is logged or stored.
enum AntigravitySessions {
    static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".gemini", directoryHint: .isDirectory)
            .appending(path: "antigravity-cli", directoryHint: .isDirectory)
    }

    /// The folder's top-level, unarchived sessions that have at least one step and a backing `.db` file, newest first.
    static func list(folder: String, root: URL, isOpen: (URL, UUID) -> Bool = Self.isOpen) -> [PastSession] {
        let dbURL = root.appending(path: "conversation_summaries.db", directoryHint: .notDirectory)
        let fileKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let dbValues = try? dbURL.resourceValues(forKeys: fileKeys),
              dbValues.isRegularFile == true, dbValues.isSymbolicLink != true else { return [] }

        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)

        let sql = """
            SELECT conversation_id, title, last_modified_time, workspace_uris
            FROM conversation_summaries
            WHERE non_top_level = 0 AND step_count > 0
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
        defer { sqlite3_finalize(statement) }

        let target = normalizedPath(folder)
        let conversationsDir = root.appending(path: "conversations", directoryHint: .isDirectory)
        let annotationsDir = root.appending(path: "annotations", directoryHint: .isDirectory)
        var results: [PastSession] = []

        while sqlite3_step(statement) == SQLITE_ROW {
            guard let rawID = columnText(statement, 0), let id = UUID(uuidString: rawID),
                  let rawURIs = columnText(statement, 3),
                  matchesFolder(rawURIs, normalizedTarget: target) else { continue }

            let name = id.uuidString.lowercased()
            let conversationFile = conversationsDir.appending(path: "\(name).db", directoryHint: .notDirectory)
            guard let values = try? conversationFile.resourceValues(forKeys: fileKeys),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }

            let annotationFile = annotationsDir.appending(path: "\(name).pbtxt", directoryHint: .notDirectory)
            if let av = try? annotationFile.resourceValues(forKeys: fileKeys),
               av.isRegularFile == true, av.isSymbolicLink != true,
               let data = try? Data(contentsOf: annotationFile),
               isArchived(annotationData: data) {
                continue
            }

            let rawTitle = columnText(statement, 1)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty ? nil : rawTitle
            let rawTime = columnText(statement, 2)
            let modified = rawTime.flatMap(parseDate) ?? values.contentModificationDate ?? .distantPast
            results.append(PastSession(agent: .agy, id: id, title: title, modified: modified, isOpen: isOpen(root, id)))
        }

        return results.sorted { $0.modified > $1.modified }
    }

    /// Whether `workspaceURIsJSON` (a JSON array of `file://` URLs) contains `folder`.
    static func matchesFolder(_ workspaceURIsJSON: String, folder: String) -> Bool {
        matchesFolder(workspaceURIsJSON, normalizedTarget: normalizedPath(folder))
    }

    private static func matchesFolder(_ workspaceURIsJSON: String, normalizedTarget: String) -> Bool {
        guard let data = workspaceURIsJSON.data(using: .utf8),
              let uris = try? JSONSerialization.jsonObject(with: data) as? [String] else { return false }
        return uris.contains { uri in
            guard let url = URL(string: uri), url.isFileURL else { return false }
            return normalizedPath(url.path) == normalizedTarget
        }
    }

    private static func normalizedPath(_ path: String) -> String {
        let resolved = URL(filePath: path).resolvingSymlinksInPath().standardizedFileURL.path
        return resolved.count > 1 && resolved.hasSuffix("/") ? String(resolved.dropLast()) : resolved
    }

    /// Parses Go's `time.Time` SQLite text (`2027-01-01 14:06:27.678066+00:00`) or ISO 8601; nil for unparseable.
    static func parseDate(_ raw: String) -> Date? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 19 else { return nil }
        let sepIndex = text.index(text.startIndex, offsetBy: 10)
        if text[sepIndex] == " " { text.replaceSubrange(sepIndex...sepIndex, with: "T") }
        // Truncate fractional seconds past milliseconds so ISO8601DateFormatter accepts micro/nanoseconds reliably.
        if let dot = text.firstIndex(of: "."),
           let tz = text[dot...].firstIndex(where: { $0 == "Z" || $0 == "z" || $0 == "+" || $0 == "-" }) {
            let fracStart = text.index(after: dot)
            let frac = text[fracStart..<tz]
            let capped = frac.count > 3 ? String(frac.prefix(3)) : String(frac).padding(toLength: 3, withPad: "0", startingAt: 0)
            text.replaceSubrange(fracStart..<tz, with: capped)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter.date(from: text)
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    /// Whether an annotation `.pbtxt` file sets `archived: true` outside quoted string values.
    static func isArchived(annotationData data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return false }
        var unquoted = ""
        var inQuotes = false
        var escaped = false
        for scalar in text.unicodeScalars {
            if inQuotes {
                if escaped { escaped = false }
                else if scalar == "\\" { escaped = true }
                else if scalar == "\"" { inQuotes = false }
            } else if scalar == "\"" {
                inQuotes = true
                unquoted.append(" ")
            } else {
                unquoted.unicodeScalars.append(scalar)
            }
        }
        return unquoted.firstMatch(of: /(?:^|[\s{,])archived\s*:\s*true(?:$|[\s},])/) != nil
    }

    /// Whether `id` is currently open in an `agy` session: `agy` holds an exclusive `flock` on `presence/<id>.lock`.
    static func isOpen(root: URL, id: UUID) -> Bool {
        let lock = root
            .appending(path: "presence", directoryHint: .isDirectory)
            .appending(path: "\(id.uuidString.lowercased()).lock", directoryHint: .notDirectory)
        return isLocked(lock)
    }

    /// Non-blocking shared `flock` probe: true when another open file description holds an exclusive lock on `url`.
    /// Never creates the file and never follows symlinks.
    static func isLocked(_ url: URL) -> Bool {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) == 0 {
            flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }

    /// Hands each session's files and `brain/<id>` folder to `trash`: never a symbolic link, and never a session
    /// open right now (checked here rather than when the list was read). Leaves `conversation_summaries.db` untouched
    /// so putting a session back from the Trash restores it, and `list` requires `conversations/<id>.db` to exist.
    static func trash(_ ids: [UUID], root: URL, isOpen: (URL, UUID) -> Bool = Self.isOpen,
                      using trash: (URL) throws -> Void) throws {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]
        for id in ids where !isOpen(root, id) {
            let name = id.uuidString.lowercased()
            let files = [
                root.appending(path: "conversations").appending(path: "\(name).db", directoryHint: .notDirectory),
                root.appending(path: "conversations").appending(path: "\(name).db-wal", directoryHint: .notDirectory),
                root.appending(path: "conversations").appending(path: "\(name).db-shm", directoryHint: .notDirectory),
                root.appending(path: "annotations").appending(path: "\(name).pbtxt", directoryHint: .notDirectory),
                root.appending(path: "presence").appending(path: "\(name).lock", directoryHint: .notDirectory),
            ]
            for file in files {
                if let v = try? file.resourceValues(forKeys: keys), v.isSymbolicLink != true, v.isRegularFile == true {
                    try trash(file)
                }
            }
            let brain = root.appending(path: "brain").appending(path: name, directoryHint: .notDirectory)
            if let v = try? brain.resourceValues(forKeys: keys), v.isSymbolicLink != true, v.isDirectory == true {
                try trash(brain)
            }
        }
    }

    /// The line typed into the tab's shell: only these two, with an id that parsed as a UUID.
    static func command(resuming id: UUID?) -> String {
        id.map { "agy --resume \($0.uuidString.lowercased())" } ?? "agy --continue"
    }

    private static func columnText(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard let cString = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: cString)
    }
}
