import Darwin
import Foundation

/// An agent whose past sessions xpnd lists in the past-sessions panel.
enum PastSessionAgent: String, CaseIterable, Hashable, Sendable {
    case claude
    case agy

    /// Program name as `AgentWatch` and `AgentIcon` know it.
    var program: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .agy: "Antigravity"
        }
    }

    var continueCommand: String { command(resuming: nil) }

    var resumeVerb: String {
        switch self {
        case .claude: "claude --resume"
        case .agy: "agy --resume"
        }
    }

    func command(resuming id: UUID?) -> String {
        switch self {
        case .claude: ClaudeSessions.command(resuming: id)
        case .agy: AntigravitySessions.command(resuming: id)
        }
    }
}

/// One of a folder's past agent sessions, as the past-sessions panel lists it.
struct PastSession: Identifiable, Equatable, Sendable {
    let agent: PastSessionAgent
    let id: UUID
    /// The agent's own title for it; nil shows "Untitled session".
    let title: String?
    let modified: Date
    /// Running now, here or elsewhere: no resume and no trash, so its files never move while the agent writes them.
    let isOpen: Bool

    init(agent: PastSessionAgent = .claude, id: UUID, title: String?, modified: Date, isOpen: Bool) {
        self.agent = agent
        self.id = id
        self.title = title
        self.modified = modified
        self.isOpen = isOpen
    }
}

/// Claude Code's saved sessions for a folder (read from its private format, checked against 2.1.345):
/// `~/.claude/projects/<folder>/<uuid>.jsonl`, `<folder>` being the absolute path with every UTF-16 unit that isn't an
/// ASCII letter or digit made `-`; titles are `{"type":"ai-title","aiTitle":…}` lines, newest last; running sessions
/// are `~/.claude/sessions/<pid>.json` with `pid` and `sessionId`. Anything unreadable is skipped, never an error.
/// Nothing read here is logged or stored.
enum ClaudeSessions {
    static var root: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude") }

    /// How much of a file's start is searched for a message from the user, and of its end for the newest title.
    static let headBytes = 64 * 1024
    static let tailBytes = 256 * 1024

    // shortcut: paths Claude Code shortens (over ~200 characters) aren't matched, so show no sessions; upgrade if users hit it
    static func projectFolder(for folder: String, root: URL) -> URL {
        let encoded = String(folder.utf16.map { unit -> Character in
            let isAlnum = (0x30...0x39).contains(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit)
            return isAlnum ? Character(Unicode.Scalar(UInt8(unit))) : "-"
        })
        return root.appending(path: "projects").appending(path: encoded, directoryHint: .isDirectory)
    }

    /// The folder's sessions that got a message from the user, newest first.
    static func list(folder: String, root: URL, isAlive: (pid_t) -> Bool) -> [PastSession] {
        let projects = projectFolder(for: folder, root: root)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: keys) else { return [] }
        let open = openIDs(root: root, isAlive: isAlive)
        return files.compactMap { url -> PastSession? in
            guard url.pathExtension == "jsonl", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            guard let head = try? handle.read(upToCount: headBytes), hasUserMessage(head: head),
                  let size = try? handle.seekToEnd() else { return nil }
            let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
            var tail = (try? handle.seek(toOffset: start)).flatMap { try? handle.readToEnd() } ?? Data()
            // Read from the middle, the first line is likely cut.
            if start > 0, let newline = tail.firstIndex(of: UInt8(ascii: "\n")) { tail = tail[(newline + 1)...] }
            return PastSession(id: id, title: title(inTail: tail), modified: values.contentModificationDate ?? .distantPast,
                               isOpen: open.contains(id))
        }
        .sorted { $0.modified > $1.modified }
    }

    /// The newest complete `ai-title` in `data`; a cut last line is skipped as unparseable.
    static func title(inTail data: Data) -> String? {
        data.split(separator: UInt8(ascii: "\n")).reversed().lazy.compactMap { line -> String? in
            guard line.range(of: Data("\"ai-title\"".utf8)) != nil,
                  let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["type"] as? String == "ai-title", let title = object["aiTitle"] as? String else { return nil }
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }.first
    }

    /// Whether the session got a message from the user, which a session `claude --resume` offers has.
    static func hasUserMessage(head data: Data) -> Bool {
        data.range(of: Data(#""type":"user""#.utf8)) != nil
    }

    /// The sessions running now: those whose `sessions/<pid>.json` names a live process.
    static func openIDs(root: URL, isAlive: (pid_t) -> Bool) -> Set<UUID> {
        let folder = root.appending(path: "sessions")
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return Set(files.compactMap { url -> UUID? in
            guard url.pathExtension == "json", let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = object["pid"] as? Int, let raw = object["sessionId"] as? String,
                  let id = UUID(uuidString: raw), let pid32 = pid_t(exactly: pid), isAlive(pid32) else { return nil }
            return id
        })
    }

    /// Hands each session's file, and its folder of the same name if there is one, to `trash`: never a symbolic link,
    /// and nothing for a session running now, checked here rather than when the list was read.
    static func trash(_ ids: [UUID], folder: String, root: URL, isAlive: (pid_t) -> Bool, using trash: (URL) throws -> Void) throws {
        let open = openIDs(root: root, isAlive: isAlive)
        let projects = projectFolder(for: folder, root: root)
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]
        for id in ids where !open.contains(id) {
            let name = id.uuidString.lowercased()
            // Resource values describe a link itself, not what it points to.
            let file = projects.appending(path: "\(name).jsonl", directoryHint: .notDirectory)
            if let v = try? file.resourceValues(forKeys: keys), v.isSymbolicLink != true, v.isRegularFile == true { try trash(file) }
            let directory = projects.appending(path: name, directoryHint: .notDirectory)
            if let v = try? directory.resourceValues(forKeys: keys), v.isSymbolicLink != true, v.isDirectory == true { try trash(directory) }
        }
    }

    /// The line typed into the tab's shell: only these two, with an id that parsed as a UUID.
    static func command(resuming id: UUID?) -> String {
        id.map { "claude --resume \($0.uuidString.lowercased())" } ?? "claude --continue"
    }

    static func isAlive(_ pid: pid_t) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }
}
