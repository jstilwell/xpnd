import Foundation
import Observation

/// What the Files drawer shows for one tab: a folder's rows (with open folders expanded in place) and the actions on
/// them. Every failure becomes plain `problem` text, cleared by the next action that works.
@MainActor @Observable final class FilesDrawerModel {
    struct Row: Identifiable, Equatable {
        let path: String
        let entry: SFTPEntry
        let depth: Int
        var expanded: Bool
        /// False for a name that can't be sent back: names are decoded lossily, so U+FFFD marks bytes that weren't
        /// UTF-8, and a path with `/`, NUL or a control character would mean something else.
        let isUsable: Bool

        /// The path's bytes: two names can be equal to Swift and still be two files on Linux (é as one character, or as
        /// e and an accent), and an action on one must not take the other.
        var id: Data { Data(path.utf8) }
    }

    private(set) var path = "/"
    private(set) var rows: [Row] = []
    private(set) var asRoot = false
    var problem: String?
    private(set) var loading = false
    @ObservationIgnored private var uploads = 0
    var isUploading: Bool { uploads > 0 }

    @ObservationIgnored private let client: @MainActor (Bool) async throws(SFTPError) -> any RemoteFiles
    @ObservationIgnored private let shellFolder: @MainActor () async -> String?
    @ObservationIgnored private let lastFolder: String?
    @ObservationIgnored private var expandedPaths: Set<Row.ID> = []
    /// Bumped by every action that replaces the rows, so a slower one that finishes later is dropped.
    @ObservationIgnored private var generation = 0
    /// Folders whose rows are being fetched, so a second tap doesn't insert them twice.
    @ObservationIgnored private var expanding: Set<Row.ID> = []

    private enum Outcome { case shown, failed, superseded }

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
        var began = generation
        var failure: String?
        var candidates: [String] = []
        if let folder = await shellFolder() { candidates.append(folder) }
        if let lastFolder { candidates.append(lastFolder) }
        // Anything that moved the view while the shell was asked wins.
        guard generation == began else { return }
        for folder in candidates {
            switch await show(folder) {
            case .shown, .superseded: return
            case .failed:
                failure = problem
                began = generation
            }
        }
        do {
            let files = try await client(asRoot)
            let home = try await files.realpath(".")
            guard generation == began else { return }
            if await show(home) != .failed { return }
        } catch { failure = Self.text(error, missing: "No such folder.") }
        if generation == began { problem = problem ?? failure }
    }

    /// `folder` as the user typed it: `~`, a relative path and a trailing slash all work.
    func go(typed folder: String) async {
        let folder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !folder.isEmpty else { return }
        _ = await show(folder, typed: true)
    }

    /// `folder` is a path the server gave, exactly: a name may end in a space.
    func go(to folder: String) async { _ = await show(folder, typed: true) }

    func up() async { await go(to: Self.parent(of: path)) }

    func refresh() async { _ = await show(path, keepingOpenFolders: true) }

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
        guard await show(path, keepingOpenFolders: true) == .failed else { return }
        let reason = problem
        asRoot = before
        if before { _ = await show(path, keepingOpenFolders: true) }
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
        guard expanding.insert(row.id).inserted else { return }
        defer { expanding.remove(row.id) }
        let mine = generation
        loading = true
        defer { if mine == generation { loading = false } }
        do {
            let files = try await client(asRoot)
            let children = try await rowsIn(row.path, depth: row.depth + 1, files: files)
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
        await act(checking: name) { files in
            let target = Self.child(folder, name)
            guard try await !Self.exists(target, files) else { return "“\(name)” already exists." }
            try await files.makeFolder(target)
            return nil
        }
    }

    func rename(_ row: Row, to name: String) async {
        guard row.isUsable else { return problem = Self.unusable }
        await act(checking: name) { files in
            // Asked first: OpenSSH says only "Failure" to a taken name, and some servers replace the file.
            let target = Self.child(Self.parent(of: row.path), name)
            guard try await !Self.exists(target, files) else { return "“\(name)” already exists." }
            try await files.rename(row.path, to: target)
            return nil
        }
    }

    func delete(_ row: Row) async {
        guard row.isUsable else { return problem = Self.unusable }
        let name = row.entry.name
        await act { files in
            // A link to a folder is removed as a file.
            if row.entry.attributes.isDirectory, !row.entry.attributes.isSymlink {
                guard try await files.isEmpty(row.path) else { return "“\(name)” isn't empty." }
                try await files.removeFolder(row.path)
            } else {
                try await files.remove(row.path)
            }
            return nil
        }
    }

    enum ReplaceChoice { case replace, skip, replaceAll }

    /// Sends Finder files into `folder`. A name already there is replaced only when `replace` (asked with the name, and
    /// whether more files follow) says so: OpenSSH answers an exclusive create of an existing file with a bare FAILURE,
    /// so each target is looked up first. A file the server refuses doesn't stop the rest; the problem names it.
    func upload(_ urls: [URL], into folder: String, replace: (_ name: String, _ more: Bool) async -> ReplaceChoice) async {
        uploads += 1
        defer { uploads -= 1 }
        await act { first in
            var files = first
            var refusal: String?
            var failed: [String] = [], reason = ""
            var replaceAll = false
            files: for (index, url) in urls.enumerated() {
                let name = url.lastPathComponent.precomposedStringWithCanonicalMapping // as Linux tools and people type é
                var target = Self.child(folder, name)
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    refusal = "“\(name)” is a folder. Use Upload File… to send files."
                } else if !Self.isSendable(name) {
                    refusal = Self.unusable
                } else {
                    do throws(SFTPError) {
                        var taken = try await Self.exists(target, files)
                        // Earlier versions, and other Macs, send the accents split off: that file is this one, not a twin.
                        let split = Self.child(folder, name.decomposedStringWithCanonicalMapping)
                        if !taken, !split.utf8.elementsEqual(target.utf8), try await Self.exists(split, files) {
                            (target, taken) = (split, true)
                        }
                        if taken, !replaceAll {
                            let choice = await replace(name, index < urls.count - 1)
                            files = try await client(asRoot) // the question may outlast an idle session, Skip too
                            switch choice {
                            case .skip: continue
                            case .replaceAll: replaceAll = true
                            case .replace: break
                            }
                        }
                        try await files.create(target, from: url)
                    } catch {
                        failed.append("“\(name)”")
                        reason = Self.text(error, missing: "Not found.")
                        switch error {
                        case .status, .local: continue
                        default: break
                        }
                        // The connection is gone or the disk is full: the rest would fail too.
                        failed += urls[(index + 1)...].map { "“\($0.lastPathComponent)”" }
                        break files
                    }
                }
            }
            guard !failed.isEmpty else { return refusal }
            return "Couldn't upload \(ListFormatter.localizedString(byJoining: failed)): \(reason)"
        }
    }

    private static func exists(_ path: String, _ files: any RemoteFiles) async throws(SFTPError) -> Bool {
        do throws(SFTPError) {
            _ = try await files.stat(path)
            return true
        } catch {
            if case .status(SFTPStatus.noSuchFile, _) = error { return false }
            throw error
        }
    }

    /// Download…: the server file to `destination`, which is replaced only once the download is whole.
    func download(_ row: Row, to destination: URL) async {
        guard row.isUsable else { return problem = Self.unusable }
        let manager = FileManager.default
        do {
            let folder = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
            defer { try? manager.removeItem(at: folder) }
            let whole = folder.appending(path: destination.lastPathComponent)
            _ = try await client(asRoot).download(row.path, to: whole)
            EditFolder.quarantine(whole)
            if manager.fileExists(atPath: destination.path) {
                _ = try manager.replaceItemAt(destination, withItemAt: whole)
            } else {
                try manager.moveItem(at: whole, to: destination)
            }
            problem = nil
        } catch let error as SFTPError {
            problem = Self.text(error, missing: "Not found.")
        } catch {
            problem = "Couldn't save the download."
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
    private func show(_ folder: String, typed: Bool = false, keepingOpenFolders: Bool = false) async -> Outcome {
        generation += 1
        let mine = generation
        loading = true
        defer { if mine == generation { loading = false } }
        let saved = expandedPaths
        if !keepingOpenFolders { expandedPaths = [] }
        do {
            let files = try await client(asRoot)
            let target = typed ? try await resolve(folder, files) : folder
            let list = try await rowsIn(target, depth: 0, files: files)
            guard mine == generation else { return .superseded }
            path = target
            rows = list
            problem = nil
            return .shown
        } catch {
            guard mine == generation else { return .superseded }
            expandedPaths = saved
            problem = Self.text(error, missing: "No such folder.")
            return .failed
        }
    }

    /// A typed path as an absolute, normalised one: `~` is the home folder, a relative path starts at the current folder.
    private func resolve(_ typed: String, _ files: any RemoteFiles) async throws(SFTPError) -> String {
        var full = typed
        if typed == "~" || typed.hasPrefix("~/") {
            let home = try await files.realpath(".")
            full = typed == "~" ? home : Self.child(home, String(typed.dropFirst(2)))
        } else if !typed.hasPrefix("/") {
            full = Self.child(path, typed)
        }
        while full.count > 1, full.hasSuffix("/") { full.removeLast() }
        return try await files.realpath(full)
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
            let path = Self.child(folder, entry.name)
            var row = Row(path: path, entry: entry, depth: depth, expanded: false, isUsable: Self.isSendable(entry.name))
            var inside: [Row] = []
            if row.isUsable, entry.attributes.isDirectory, expandedPaths.contains(row.id) {
                do {
                    inside = try await rowsIn(path, depth: depth + 1, files: files)
                    row.expanded = true
                } catch { expandedPaths.remove(row.id) }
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

    static func text(_ error: SFTPError, missing: String) -> String {
        switch error {
        case let .status(code, message):
            switch code {
            case SFTPStatus.permissionDenied: "Permission denied."
            case SFTPStatus.noSuchFile: missing
            default: message.isEmpty ? "The server refused that." : "The server said: \(message)"
            }
        case .protocolError: "The server sent a reply xpnd couldn't read."
        case let .closed(detail): detail.isEmpty || detail == "not connected" ? "The connection is no longer up." : detail
        case let .local(message), let .sudo(message): message
        case .incompleteWrite: "The upload didn't finish, so the server's file may be incomplete."
        }
    }
}
