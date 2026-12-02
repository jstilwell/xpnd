import CoreServices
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

    /// Marks a file from a server as downloaded, so Gatekeeper checks it if it's ever opened in something that runs it.
    /// Best effort: the copy opens in an editor either way.
    static func quarantine(_ url: URL) {
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            kLSQuarantineAgentNameKey as String: "xpnd",
        ]
        var target = url
        try? target.setResourceValues(values)
    }

    /// Removes one copy's own folder, then its connection's folder if nothing else is left in it: copies from an
    /// earlier run, which may hold an edit that never reached the server, stay for `cleanUp`.
    static func clear(copy url: URL) {
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: folder)
        rmdir(folder.deletingLastPathComponent().path) // fails, and keeps it, unless empty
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

/// Calls `onSave` (on the main actor, after a quiet `debounce`) when the file may have been saved. Two signals:
/// the file's folder (a rename over the file, which leaves a descriptor on the file itself on the old inode) and
/// a 1 s poll of the file's date and size (an in-place write, which a folder event never reports). If the folder
/// can't be opened the poll alone runs. Spurious fires are fine; a missed save is not.
final class SaveWatcher: @unchecked Sendable {
    private let source: DispatchSourceFileSystemObject?
    private let timer: DispatchSourceTimer
    private let lock = NSLock()
    private var pending: Task<Void, Never>?
    private var lastSeen: [Int64]
    private let file: URL
    private let debounce: Duration
    private let onSave: @MainActor () -> Void

    init(file: URL, debounce: Duration = .milliseconds(300), onSave: @escaping @MainActor () -> Void) {
        self.file = file
        self.debounce = debounce
        self.onSave = onSave
        lastSeen = Self.stamp(file)
        let fd = open(file.deletingLastPathComponent().path, O_EVTONLY)
        source = fd < 0 ? nil : DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .global())
        timer = DispatchSource.makeTimerSource(queue: .global())
        source?.setEventHandler { [weak self] in self?.fire() }
        source?.setCancelHandler { close(fd) }
        source?.resume()
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = Self.stamp(file)
            lock.lock(); let changed = now != lastSeen; lastSeen = now; lock.unlock()
            if changed { fire() }
        }
        timer.resume()
    }

    private static func stamp(_ file: URL) -> [Int64] {
        var info = stat()
        guard stat(file.path, &info) == 0 else { return [] }
        return [Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec), Int64(info.st_size)]
    }

    private func fire() {
        lock.lock(); defer { lock.unlock() }
        pending?.cancel()
        let (debounce, onSave) = (debounce, onSave)
        pending = Task { @MainActor in
            try? await Task.sleep(for: debounce)
            if !Task.isCancelled { onSave() }
        }
    }

    func cancel() {
        source?.cancel()
        timer.cancel()
        lock.lock(); defer { lock.unlock() }
        pending?.cancel()
    }

    deinit { cancel() }
}
