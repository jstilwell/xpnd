import Foundation
import Observation

/// What the Files drawer shows for one tab: a folder's rows (with open folders expanded in place) and the actions on
/// them. Every failure becomes plain `problem` text, cleared by the next action that works.
@MainActor @Observable final class FilesDrawerModel {
    struct Row: Identifiable, Equatable {
        /// The full path.
        let id: String
        let entry: SFTPEntry
        let depth: Int
        var expanded: Bool
        /// False for a name that can't be sent back: names are decoded lossily, so U+FFFD marks bytes that weren't
        /// UTF-8, and a path with `/`, NUL or a control character would mean something else.
        let isUsable: Bool
    }

    private(set) var path = "/"
    private(set) var rows: [Row] = []
    private(set) var asRoot = false
    var problem: String?
    private(set) var loading = false

    @ObservationIgnored private let client: @MainActor (Bool) async throws(SFTPError) -> any RemoteFiles
    @ObservationIgnored private let shellFolder: @MainActor () async -> String?
    @ObservationIgnored private let lastFolder: String?
    @ObservationIgnored private var expandedPaths: Set<String> = []
    /// Bumped by every action that replaces the rows, so a slower one that finishes later is dropped.
    @ObservationIgnored private var generation = 0

    init(
        client: @escaping @MainActor (Bool) async throws(SFTPError) -> any RemoteFiles,
        shellFolder: @escaping @MainActor () async -> String?,
        lastFolder: String?
    ) {
        self.client = client
        self.shellFolder = shellFolder
        self.lastFolder = lastFolder
    }

    static func needsSizeWarning(_ attributes: SFTPAttributes) -> Bool { (attributes.size ?? 0) > 10_000_000 }

    // MARK: Browsing

    func start() async {
        var failure: String?
        var candidates: [String] = []
        if let folder = await shellFolder() { candidates.append(folder) }
        if let lastFolder { candidates.append(lastFolder) }
        for folder in candidates {
            if await show(folder, missing: "No such folder.") { return }
            failure = problem
        }
        do {
            let files = try await client(asRoot)
            let home = try await files.realpath(".")
            if await show(home, missing: "No such folder.") { return }
        } catch { failure = Self.text(error, missing: "No such folder.") }
        problem = problem ?? failure
    }

    func go(to folder: String) async { _ = await show(folder, missing: "No such folder.") }

    func up() async { await go(to: Self.parent(of: path)) }

    func refresh() async { _ = await show(path, missing: "No such folder.", keepingOpenFolders: true) }

    func goToShellFolder() async {
        guard let folder = await shellFolder() else {
            problem = "Couldn't tell which folder the shell is in."
            return
        }
        await go(to: folder)
    }

    func setRoot(_ on: Bool) async {
        guard on != asRoot else { return }
        let before = asRoot
        asRoot = on
        if await show(path, missing: "No such folder.", keepingOpenFolders: true) { return }
        let reason = problem
        asRoot = before
        if before != on, before { _ = await show(path, missing: "No such folder.", keepingOpenFolders: true) }
        problem = reason
    }

    func toggle(_ row: Row) async {
        guard row.entry.attributes.isDirectory, row.isUsable, let at = rows.firstIndex(where: { $0.id == row.id }) else { return }
        if rows[at].expanded {
            expandedPaths.remove(row.id)
            rows[at].expanded = false
            let end = rows[(at + 1)...].firstIndex { $0.depth <= row.depth } ?? rows.endIndex
            rows.removeSubrange((at + 1) ..< end)
            return
        }
        let mine = generation
        loading = true
        defer { if mine == generation { loading = false } }
        do {
            let files = try await client(asRoot)
            let children = try await rowsIn(row.id, depth: row.depth + 1, files: files)
            // A refresh, navigation or root switch since then owns the rows now.
            guard mine == generation, let now = rows.firstIndex(where: { $0.id == row.id }) else { return }
            expandedPaths.insert(row.id)
            rows[now].expanded = true
            rows.insert(contentsOf: children, at: now + 1)
            problem = nil
        } catch { if mine == generation { problem = Self.text(error, missing: "No such folder.") } }
    }

    // MARK: File operations

    func newFolder(named name: String, in folder: String) async {
        await act(checking: name) { files in try await files.makeFolder(Self.child(folder, name)); return nil }
    }

    func rename(_ row: Row, to name: String) async {
        guard row.isUsable else { return problem = Self.unusable }
        await act(checking: name) { files in
            try await files.rename(row.id, to: Self.child(Self.parent(of: row.id), name))
            return nil
        }
    }

    func delete(_ row: Row) async {
        guard row.isUsable else { return problem = Self.unusable }
        let name = row.entry.name
        await act { files in
            // A link to a folder is removed as a file.
            if row.entry.attributes.isDirectory, !row.entry.attributes.isSymlink {
                guard try await files.list(row.id).isEmpty else { return "“\(name)” isn't empty." }
                try await files.removeFolder(row.id)
            } else {
                try await files.remove(row.id)
            }
            return nil
        }
    }

    func upload(_ urls: [URL], into folder: String) async {
        await act { files in
            var refusal: String?
            for url in urls {
                let name = url.lastPathComponent
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    refusal = "“\(name)” is a folder. Use Upload File… to send files."
                } else if !Self.isSendable(name) {
                    refusal = Self.unusable
                } else {
                    try await files.create(Self.child(folder, name), from: url)
                }
            }
            return refusal
        }
    }

    // MARK: Internals

    private static let unusable = "That name can't be used here."

    /// Runs `work` against the server, then re-lists. A returned string is a refusal shown after the re-list (which
    /// would otherwise clear it).
    private func act(checking name: String? = nil, _ work: (any RemoteFiles) async throws -> String?) async {
        if let name, !Self.isSendable(name) { return problem = Self.unusable }
        var refusal: String?
        do {
            refusal = try await work(try await client(asRoot))
        } catch {
            problem = Self.text(error as? SFTPError ?? .protocolError(""), missing: "Not found.")
            return
        }
        await refresh()
        if let refusal { problem = refusal }
    }

    /// Lists `folder` and, on success, makes it the current one. A failure leaves everything as it was.
    private func show(_ folder: String, missing: String, keepingOpenFolders: Bool = false) async -> Bool {
        generation += 1
        let mine = generation
        loading = true
        defer { if mine == generation { loading = false } }
        let saved = expandedPaths
        if !keepingOpenFolders { expandedPaths = [] }
        do {
            let files = try await client(asRoot)
            let list = try await rowsIn(folder, depth: 0, files: files)
            guard mine == generation else { return false }
            path = folder
            rows = list
            problem = nil
            return true
        } catch {
            if mine == generation {
                expandedPaths = saved
                problem = Self.text(error, missing: missing)
            }
            return false
        }
    }

    /// The rows of `folder`, with each folder in `expandedPaths` followed by its own rows. A folder that can't be read
    /// any more is left closed.
    private func rowsIn(_ folder: String, depth: Int, files: any RemoteFiles) async throws(SFTPError) -> [Row] {
        let entries = try await files.list(folder).sorted {
            let (a, b) = ($0.attributes.isDirectory, $1.attributes.isDirectory)
            return a != b ? a : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        var out: [Row] = []
        for entry in entries {
            let id = Self.child(folder, entry.name)
            var row = Row(id: id, entry: entry, depth: depth, expanded: false, isUsable: Self.isSendable(entry.name))
            var inside: [Row] = []
            if row.isUsable, entry.attributes.isDirectory, expandedPaths.contains(id) {
                do {
                    inside = try await rowsIn(id, depth: depth + 1, files: files)
                    row.expanded = true
                } catch { expandedPaths.remove(id) }
            }
            out.append(row)
            out += inside
        }
        return out
    }

    static func child(_ folder: String, _ name: String) -> String { folder == "/" ? "/" + name : folder + "/" + name }

    static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return "/" }
        return String(path[..<slash])
    }

    private static func isSendable(_ name: String) -> Bool {
        !name.isEmpty && !name.unicodeScalars.contains { $0 == "/" || $0 == "\u{FFFD}" || $0.properties.generalCategory == .control }
    }

    private static func text(_ error: SFTPError, missing: String) -> String {
        switch error {
        case let .status(code, message):
            switch code {
            case SFTPStatus.permissionDenied: "Permission denied."
            case SFTPStatus.noSuchFile: missing
            default: message.isEmpty ? "The server refused that." : "The server said: \(message)"
            }
        case .protocolError: "The server sent a reply xpnd couldn't read."
        case let .closed(detail): detail.isEmpty || detail == "not connected" ? "The connection is no longer up." : detail
        case .incompleteWrite: "The upload didn't finish, so the server's file may be incomplete."
        }
    }
}
