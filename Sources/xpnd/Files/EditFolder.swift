import Foundation

/// Where a server file's private copy lives while it's edited: `<root>/<connection>/<UUID>/<safe name>`, every
/// folder 0700. The copy itself is made by the download (O_EXCL, 0600), so only the folders are made here.
enum EditFolder {
    static func root() -> URL {
        ConnectionStore.defaultURL.deletingLastPathComponent().appending(path: "edit", directoryHint: .isDirectory)
    }

    static func newCopyURL(connectionID: Connection.ID, remoteName: String, root: URL) throws -> URL {
        let folder = root.appending(path: connectionID.uuidString, directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Created one level at a time so each gets 0700, not just the last.
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let name = RDPDropFolder.safeName(remoteName, existing: [])
        return folder.appending(path: name.isEmpty ? "file" : name)
    }

    static func clear(connectionID: Connection.ID, root: URL) {
        try? FileManager.default.removeItem(at: root.appending(path: connectionID.uuidString, directoryHint: .isDirectory))
    }

    /// Removes each connection's folder whose newest content is more than seven days old.
    static func cleanUp(root: URL, now: Date) {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for folder in folders {
            var newest = modified(folder)
            if let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) {
                for case let item as URL in walker { newest = max(newest ?? .distantPast, modified(item) ?? .distantPast) }
            }
            // An unreadable date is kept, never removed.
            if let newest, now.timeIntervalSince(newest) > 7 * 86400 { try? fm.removeItem(at: folder) }
        }
    }

    private static func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}

/// Calls `onSave` (on the main actor, after a quiet `debounce`) when something in the file's folder changes.
/// The folder is watched, not the file: most editors save by renaming a new file over the old one, which would
/// leave a descriptor on the file pointing at the replaced inode.
final class SaveWatcher: @unchecked Sendable {
    private let source: DispatchSourceFileSystemObject
    private let lock = NSLock()
    private var pending: Task<Void, Never>?

    init(file: URL, debounce: Duration = .milliseconds(300), onSave: @escaping @MainActor () -> Void) {
        let fd = open(file.deletingLastPathComponent().path, O_EVTONLY)
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .global())
        source.setEventHandler { [weak self] in
            guard let self else { return }
            lock.lock(); defer { lock.unlock() }
            pending?.cancel()
            pending = Task { @MainActor in
                try? await Task.sleep(for: debounce)
                if !Task.isCancelled { onSave() }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
    }

    func cancel() {
        source.cancel()
        lock.lock(); defer { lock.unlock() }
        pending?.cancel()
    }

    deinit { source.cancel() }
}
