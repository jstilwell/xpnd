import CryptoKit
import Foundation

/// A server file opened for editing: its private copy, and what the server held at the last download or upload.
struct EditedFile: Identifiable, Equatable {
    let id: UUID
    let connectionID: Connection.ID
    let connectionName: String
    /// The login (its socket) it was opened over, or moved to once that was gone. Another tab of the same connection can
    /// reach another machine.
    var socket: String
    let remotePath: String
    var asRoot: Bool
    let localURL: URL
    var baseline: SFTPAttributes
    /// SHA-256 of the bytes the server last got from (or gave to) this copy.
    var uploadedHash: Data
}

enum EditNotice: Equatable {
    case saved(String)
    case waiting(String, file: UUID)
    case failed(String, file: UUID, offerRoot: Bool)
}

/// Owns the opened copies app-wide and uploads each save over the server file it came from, only ever through
/// that file's own connection. A copy is never deleted here except by `discard`, so an edit that didn't reach the
/// server stays on disk. Never logs file contents or paths.
@MainActor @Observable final class RemoteEditing {
    private(set) var edited: [UUID: EditedFile] = [:]
    @ObservationIgnored private let login: @MainActor (Connection.ID, String?) -> String?
    @ObservationIgnored private let files: @MainActor (String, Connection.ID, Bool) async throws(SFTPError) -> any RemoteFiles
    @ObservationIgnored private let confirmOverwrite: @MainActor (EditedFile) async -> Bool
    @ObservationIgnored private let notify: @MainActor (Connection.ID, EditNotice) -> Void
    @ObservationIgnored private let openApp: @MainActor (URL, String?) -> Void
    @ObservationIgnored private let root: URL
    @ObservationIgnored private var watchers: [UUID: SaveWatcher] = [:]
    /// Files with an upload running, and those saved again meanwhile: one more upload follows, never a second at once.
    @ObservationIgnored private var uploading: Set<UUID> = []
    @ObservationIgnored private var again: Set<UUID> = []
    /// A write failed after the OPEN truncated the server file, and the login it was on: the size and time there are
    /// xpnd's own, so the next upload over that login rewrites without the conflict question.
    @ObservationIgnored private var damaged: [UUID: String] = [:]

    /// `login`: the socket to reach a connection over: the one given while it's up, else another of that connection's.
    /// `files`: a client over that socket, as root or not.
    init(login: @escaping @MainActor (Connection.ID, String?) -> String?,
         files: @escaping @MainActor (String, Connection.ID, Bool) async throws(SFTPError) -> any RemoteFiles,
         confirmOverwrite: @escaping @MainActor (EditedFile) async -> Bool,
         notify: @escaping @MainActor (Connection.ID, EditNotice) -> Void,
         openApp: @escaping @MainActor (URL, String?) -> Void, root: URL = EditFolder.root()) {
        self.login = login
        self.files = files
        self.confirmOverwrite = confirmOverwrite
        self.notify = notify
        self.openApp = openApp
        self.root = root
    }

    func open(_ remotePath: String, over socket: String, connectionID: Connection.ID, connectionName: String, asRoot: Bool,
              editor: String?) async throws(SFTPError) {
        let url: URL
        do { url = try EditFolder.newCopyURL(connectionID: connectionID, remoteName: Self.name(remotePath), root: root) } catch {
            throw .cannotSaveCopy
        }
        let attrs: SFTPAttributes
        do throws(SFTPError) {
            attrs = try await files(socket, connectionID, asRoot).download(remotePath, to: url)
        } catch {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            throw error
        }
        EditFolder.quarantine(url)
        let id = UUID()
        edited[id] = EditedFile(id: id, connectionID: connectionID, connectionName: connectionName, socket: socket, remotePath: remotePath,
                                asRoot: asRoot, localURL: url, baseline: attrs, uploadedHash: Self.hash(url) ?? Data())
        watchers[id] = SaveWatcher(file: url) { [weak self] in Task { await self?.saved(id) } }
        openApp(url, editor)
    }

    func saved(_ id: UUID) async {
        guard !uploading.contains(id) else { again.insert(id); return }
        uploading.insert(id)
        repeat { await upload(id) } while again.remove(id) != nil
        uploading.remove(id)
    }

    func retry(_ id: UUID, asRoot: Bool? = nil) async {
        if let asRoot { edited[id]?.asRoot = asRoot }
        await saved(id)
    }

    /// True while a copy of that connection holds bytes the server hasn't got; an unreadable copy counts. A copy moved
    /// or deleted in Finder doesn't: nothing is left here to send, and the question would come back until relaunch.
    func hasUnsent(_ connectionID: Connection.ID) -> Bool {
        edited.values.contains {
            $0.connectionID == connectionID && FileManager.default.fileExists(atPath: $0.localURL.path)
                && Self.hash($0.localURL) != $0.uploadedHash
        }
    }

    func discard(_ connectionID: Connection.ID) {
        for file in edited.values where file.connectionID == connectionID {
            watchers.removeValue(forKey: file.id)?.cancel()
            damaged[file.id] = nil
            edited[file.id] = nil
            EditFolder.clear(copy: file.localURL)
        }
    }

    /// A client over the login `file` belongs to, and moves it to another of its connection's when that one is gone.
    private func remote(for file: EditedFile) async throws(SFTPError) -> any RemoteFiles {
        guard let socket = login(file.connectionID, file.socket) else { throw .closed("not connected") }
        edited[file.id]?.socket = socket
        return try await files(socket, file.connectionID, file.asRoot)
    }

    private func upload(_ id: UUID) async {
        // Missing or unreadable mid-replace: the watcher fires again once the editor's save lands.
        // Read once: the bytes hashed are the bytes sent, even if the editor saves again mid-upload.
        guard let file = edited[id], let data = try? Data(contentsOf: file.localURL) else { return }
        let hash = Self.hash(data)
        guard hash != file.uploadedHash else { return }
        let name = Self.name(file.remotePath), server = file.connectionName
        do throws(SFTPError) {
            var remote = try await self.remote(for: file)
            let asked = edited[id]?.socket
            let now = try await remote.stat(file.remotePath)
            if damaged[id] == nil || damaged[id] != asked, now.size != file.baseline.size || now.mtime != file.baseline.mtime {
                guard await confirmOverwrite(file) else {
                    again.remove(id) // saves made while the question was up would only ask again
                    return notify(file.connectionID, .failed("Not saved: \(name) changed on \(server)", file: id, offerRoot: false))
                }
                // The question may outlast an idle session, or the login: the answer was about that machine only.
                guard login(file.connectionID, asked) == asked else { throw .closed("not connected") }
                remote = try await self.remote(for: edited[id] ?? file)
            }
            let attrs = try await remote.overwrite(file.remotePath, data: data)
            edited[id]?.baseline = attrs
            edited[id]?.uploadedHash = hash
            damaged[id] = nil
            notify(file.connectionID, .saved("Saved \(name) to \(server)"))
        } catch {
            if case .incompleteWrite = error {
                edited[id]?.uploadedHash = Data() // matches no hash, so the copy counts as unsent even if reverted
                damaged[id] = edited[id]?.socket
            }
            // Sudo never started (no password, or a refused one): the server is up, and the next save tries as the user.
            if file.asRoot, case .closed(let reason) = error, !reason.isEmpty, reason != "not connected" {
                edited[id]?.asRoot = false
                let what = damaged[id] != nil ? "\(name) may be incomplete on \(server)" : "Not saved: \(name) on \(server)"
                return notify(file.connectionID, .failed("\(what): \(reason)", file: id, offerRoot: true))
            }
            let notice: EditNotice = switch error {
            case .incompleteWrite:
                .failed("\(name) may be incomplete on \(server): the upload was cut off", file: id, offerRoot: false)
            case .status(SFTPStatus.noSuchFile, _):
                .failed("\(name) no longer exists on \(server)", file: id, offerRoot: false)
            case .status(SFTPStatus.permissionDenied, _):
                .failed("Not saved: no permission to write \(name) on \(server)", file: id, offerRoot: !file.asRoot)
            case .status(_, let message):
                .failed("Not saved: \(name) on \(server): \(message)", file: id, offerRoot: false)
            case .closed where damaged[id] != nil: // a Retry can't reach the server: the cut-off file still stands
                .waiting("\(name) may be incomplete on \(server), and \(server) isn't connected", file: id)
            case .closed:
                .waiting("Not uploaded: \(server) isn't connected", file: id)
            case .local(let reason):
                .failed("Not saved: \(name): \(reason)", file: id, offerRoot: false)
            case .protocolError:
                .failed("Not uploaded: \(server) stopped responding properly", file: id, offerRoot: false)
            }
            notify(file.connectionID, notice)
        }
    }

    private static func name(_ remotePath: String) -> String { (remotePath as NSString).lastPathComponent }

    // shortcut: reads and hashes whole copies on the main actor (each save, and hasUnsent from followTabs, closing and
    // quitting), so a copy past the drawer's 10 MB warning can stall the UI; move it off the main actor, or cache by
    // size and mtime, if large edits become common.
    private static func hash(_ url: URL) -> Data? { (try? Data(contentsOf: url)).map(hash) }

    private static func hash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
}
