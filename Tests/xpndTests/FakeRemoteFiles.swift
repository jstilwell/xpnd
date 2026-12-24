import Foundation
@testable import xpnd

/// An in-memory server: path to (bytes, attributes). `live` false makes every call fail as a dropped session, and a
/// path in `denied` fails every call on it with permission denied. Each call is recorded as "<op> <path>".
@MainActor final class FakeRemoteFiles: RemoteFiles {
    var files: [String: (Data, SFTPAttributes)] = [:]
    var live = true
    var denied: Set<String> = []
    /// Thrown by that operation ("stat", "list", ...) after the checks above.
    var failures: [String: SFTPError] = [:]
    /// What `list` answers instead of `files`, which can't hold two names that only look alike.
    var listing: [SFTPEntry]?
    /// `overwrite` truncates the file, as the OPEN does, then fails mid-write with `.incompleteWrite` of this message.
    var failWrite: String?
    /// Runs as `overwrite` starts: an editor saving again while the upload is under way.
    var beforeWrite: (() -> Void)?
    private(set) var calls: [String] = []
    /// The mtime the next write gets.
    private var clock: UInt32 = 1_000_000

    func put(_ path: String, _ text: String) {
        clock += 1
        files[path] = (Data(text.utf8), SFTPAttributes(size: UInt64(text.utf8.count), permissions: 0o100644, mtime: clock))
    }

    func folder(_ path: String) {
        clock += 1
        files[path] = (Data(), SFTPAttributes(permissions: 0o040755, mtime: clock))
    }

    /// What `realpath(".")` answers.
    var home = "."
    /// Makes `list` suspend, so two calls can overlap.
    var listDelay = Duration.zero

    /// Someone else changed the file on the server.
    func touch(_ path: String) {
        clock += 1
        files[path]?.1.mtime = clock
    }

    func text(_ path: String) -> String? { files[path].map { String(decoding: $0.0, as: UTF8.self) } }

    private func check(_ op: String, _ path: String) throws(SFTPError) {
        calls.append("\(op) \(path)")
        guard live else { throw .closed("not connected") }
        if denied.contains(path) { throw .status(code: SFTPStatus.permissionDenied, message: "Permission denied") }
        if let failure = failures[op] { throw failure }
    }

    private func existing(_ path: String) throws(SFTPError) -> (Data, SFTPAttributes) {
        // By bytes, as Linux does: to Swift an é in one character equals an e with an accent.
        guard let entry = files.first(where: { $0.key.utf8.elementsEqual(path.utf8) })?.value
        else { throw .status(code: SFTPStatus.noSuchFile, message: "No such file") }
        return entry
    }

    @discardableResult private func write(_ path: String, _ data: Data) -> SFTPAttributes {
        clock += 1
        var attrs = files[path]?.1 ?? SFTPAttributes(permissions: 0o100644)
        attrs.size = UInt64(data.count)
        attrs.mtime = clock
        files[path] = (data, attrs)
        return attrs
    }

    func realpath(_ path: String) async throws(SFTPError) -> String {
        try check("realpath", path)
        if path == "." { return home }
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    func list(_ path: String) async throws(SFTPError) -> [SFTPEntry] {
        try check("list", path)
        try? await Task.sleep(for: listDelay)
        if let listing { return listing }
        return try entries(path)
    }

    func isEmpty(_ path: String) async throws(SFTPError) -> Bool {
        try check("isEmpty", path)
        return try entries(path).isEmpty
    }

    private func entries(_ path: String) throws(SFTPError) -> [SFTPEntry] {
        if path != "/", files[path]?.1.isDirectory != true { throw .status(code: SFTPStatus.noSuchFile, message: "No such file") }
        let prefix = path.hasSuffix("/") ? path : path + "/"
        return files.filter { $0.key.hasPrefix(prefix) && !$0.key.dropFirst(prefix.count).contains("/") }
            .map { SFTPEntry(name: String($0.key.dropFirst(prefix.count)), attributes: $0.value.1) }
            .sorted { $0.name < $1.name }
    }

    func stat(_ path: String) async throws(SFTPError) -> SFTPAttributes {
        try check("stat", path)
        return try existing(path).1
    }

    func download(_ path: String, to url: URL) async throws(SFTPError) -> SFTPAttributes {
        try check("download", path)
        let (data, attrs) = try existing(path)
        guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw .local("Couldn't save a copy on this Mac.")
        }
        return attrs
    }

    func overwrite(_ path: String, data: Data) async throws(SFTPError) -> SFTPAttributes {
        try check("overwrite", path)
        _ = try existing(path)
        beforeWrite?()
        if let failWrite {
            clock += 1
            files[path]?.0 = Data()
            files[path]?.1.size = 0
            files[path]?.1.mtime = clock
            throw .incompleteWrite(failWrite)
        }
        return write(path, data)
    }

    func create(_ path: String, from url: URL) async throws(SFTPError) {
        try check("create", path)
        guard let data = try? Data(contentsOf: url) else { throw .local("Couldn't read that file on this Mac.") }
        write(path, data)
    }

    func makeFolder(_ path: String) async throws(SFTPError) {
        try check("makeFolder", path)
        clock += 1
        files[path] = (Data(), SFTPAttributes(permissions: 0o040755, mtime: clock))
    }

    func remove(_ path: String) async throws(SFTPError) {
        try check("remove", path)
        _ = try existing(path)
        files[path] = nil
    }

    func removeFolder(_ path: String) async throws(SFTPError) {
        try check("removeFolder", path)
        _ = try existing(path)
        files[path] = nil
    }

    func rename(_ path: String, to new: String) async throws(SFTPError) {
        try check("rename", path)
        files[new] = try existing(path)
        files[path] = nil
    }

}
