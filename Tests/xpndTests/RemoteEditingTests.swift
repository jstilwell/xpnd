import Foundation
import Testing
@testable import xpnd

private let path = "/etc/nginx/nginx.conf"

/// Polls `condition` for up to ten seconds.
@MainActor private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<1000 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

@MainActor private final class Harness {
    let user = FakeRemoteFiles()
    let root = FakeRemoteFiles()
    /// The same connection's other login, "b": another machine behind the same name.
    let other = FakeRemoteFiles()
    /// The logins up now, the selected tab's first.
    var logins = ["a"]
    /// Why sudo's `sftp-server` doesn't start.
    var rootError: SFTPError?
    let connection = UUID()
    let folder = FileManager.default.temporaryDirectory.appending(path: "xpnd-remote-\(UUID().uuidString)")
    var notices: [(Connection.ID, EditNotice)] = []
    var opened: [(URL, String?)] = []
    /// Every connection `files` was asked for.
    var requested: [Connection.ID] = []
    var answer = true
    var asked: [EditedFile] = []
    /// When set, `confirmOverwrite` waits for `answerHeld`.
    var hold = false
    private var held: CheckedContinuation<Bool, Never>?
    private(set) var editing: RemoteEditing!

    init() {
        user.put(path, "server text\n")
        root.files = user.files
        editing = RemoteEditing(
            login: { [unowned self] _, last in last.flatMap { logins.contains($0) ? $0 : nil } ?? logins.first },
            files: { [unowned self] socket, id, asRoot throws(SFTPError) -> any RemoteFiles in
                requested.append(id)
                if asRoot, let rootError { throw rootError }
                let fake = socket == "b" ? other : asRoot ? root : user
                guard id == connection, fake.live else { throw .closed("not connected") }
                return fake
            },
            confirmOverwrite: { [unowned self] file in
                asked.append(file)
                guard hold else { return answer }
                return await withCheckedContinuation { held = $0 }
            },
            notify: { [unowned self] in notices.append(($0, $1)) },
            openApp: { [unowned self] in opened.append(($0, $1)) },
            root: folder)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var isHolding: Bool { held != nil }
    func answerHeld(_ value: Bool) {
        held?.resume(returning: value)
        held = nil
    }

    /// Opens `path` and returns its record.
    func open(asRoot: Bool = false) async throws -> EditedFile {
        try await editing.open(path, over: "a", connectionID: connection, connectionName: "web1", asRoot: asRoot, editor: "com.barebones.bbedit")
        return try #require(editing.edited.values.first { $0.remotePath == path })
    }

    func edit(_ file: EditedFile, _ text: String) throws {
        try Data(text.utf8).write(to: file.localURL)
    }

    var lastNotice: EditNotice? { notices.last?.1 }
    func uploads(_ fake: FakeRemoteFiles) -> Int { fake.calls.filter { $0.hasPrefix("overwrite") }.count }
}

@MainActor struct RemoteEditingTests {
    @Test func openDownloadsAndOpensEditor() async throws {
        let h = Harness()
        let file = try await h.open()
        #expect(try String(contentsOf: file.localURL, encoding: .utf8) == "server text\n")
        #expect(file.localURL.standardizedFileURL.path.hasPrefix(h.folder.appending(path: h.connection.uuidString).standardizedFileURL.path + "/"))
        #expect(h.opened.count == 1)
        #expect(h.opened.first?.0 == file.localURL)
        #expect(h.opened.first?.1 == "com.barebones.bbedit")
        #expect(file.baseline == h.user.files[path]?.1)
        #expect(file.connectionName == "web1")
    }

    @Test func openFailureLeavesNoCopy() async throws {
        let h = Harness()
        h.user.live = false
        await #expect(throws: SFTPError.closed("not connected")) {
            try await h.editing.open(path, over: "a", connectionID: h.connection, connectionName: "web1", asRoot: false, editor: nil)
        }
        #expect(h.editing.edited.isEmpty)
        #expect(h.opened.isEmpty)
        let left = try? FileManager.default.contentsOfDirectory(atPath: h.folder.appending(path: h.connection.uuidString).path)
        #expect(left?.isEmpty ?? true)
    }

    @Test func unchangedSaveDoesNotUpload() async throws {
        let h = Harness()
        let file = try await h.open()
        await h.editing.saved(file.id)
        #expect(h.uploads(h.user) == 0)
        #expect(h.notices.isEmpty)
    }

    @Test func changedSaveUploadsAndRefreshesBaseline() async throws {
        let h = Harness()
        let file = try await h.open()
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(h.user.text(path) == "mine\n")
        #expect(h.lastNotice == .saved("Saved nginx.conf to web1"))
        #expect(h.notices.allSatisfy { $0.0 == h.connection })
        let after = try #require(h.editing.edited[file.id])
        #expect(after.baseline == h.user.files[path]?.1)
        #expect(after.uploadedHash != file.uploadedHash)
        #expect(h.requested.allSatisfy { $0 == h.connection })

        // The upload's own new mtime is the baseline now, so a second save goes without asking.
        try h.edit(file, "mine again\n")
        await h.editing.saved(file.id)
        #expect(h.user.text(path) == "mine again\n")
        #expect(h.asked.isEmpty)
    }

    @Test func serverChangeAsksAndCanRefuse() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.put(path, "theirs\n")
        h.answer = false
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(!h.asked.isEmpty)
        #expect(h.user.text(path) == "theirs\n")
        #expect(h.uploads(h.user) == 0)
        #expect(h.lastNotice == .failed("Not saved: nginx.conf changed on web1", file: file.id, offerRoot: false))
        #expect(try String(contentsOf: file.localURL, encoding: .utf8) == "mine\n")
        #expect(h.editing.hasUnsent(h.connection))
    }

    @Test func serverChangeCanBeOverwritten() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.touch(path)
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(h.asked.first?.id == file.id)
        #expect(h.user.text(path) == "mine\n")
        #expect(h.lastNotice == .saved("Saved nginx.conf to web1"))
    }

    @Test func saveToVanishedFileKeepsCopy() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.files[path] = nil
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(h.lastNotice == .failed("nginx.conf no longer exists on web1", file: file.id, offerRoot: false))
        #expect(FileManager.default.fileExists(atPath: file.localURL.path))
        #expect(h.user.files.isEmpty)
        #expect(h.editing.hasUnsent(h.connection))
    }

    @Test func saveWaitsWhenConnectionGone() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.live = false
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(h.lastNotice == .waiting("Not uploaded: web1 isn't connected", file: file.id))
        #expect(h.user.text(path) == "server text\n")

        h.user.live = true
        await h.editing.retry(file.id)
        #expect(h.user.text(path) == "mine\n")
        #expect(h.lastNotice == .saved("Saved nginx.conf to web1"))
    }

    /// Two tabs of one connection can reach different machines (round-robin DNS, or the host edited meanwhile).
    @Test func aSaveGoesToTheLoginTheFileWasOpenedOver() async throws {
        let h = Harness()
        let file = try await h.open()
        h.other.files = h.user.files
        h.logins = ["b", "a"] // the other tab is selected
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(h.user.text(path) == "mine\n")
        #expect(h.other.text(path) == "server text\n")
    }

    @Test func onceItsLoginIsGoneAFileStaysWithTheOneItMovedTo() async throws {
        let h = Harness()
        let file = try await h.open()
        h.other.files = h.user.files
        h.logins = ["b"]
        try h.edit(file, "one\n")
        await h.editing.saved(file.id)
        h.logins = ["a", "b"]
        try h.edit(file, "two\n")
        await h.editing.saved(file.id)
        #expect(h.other.text(path) == "two\n")
        #expect(h.user.text(path) == "server text\n")
    }

    /// The yes was about the machine that was asked about.
    @Test func aLoginGoneDuringTheQuestionOverwritesNothingElsewhere() async throws {
        let h = Harness()
        let file = try await h.open()
        h.other.files = h.user.files
        h.user.touch(path)
        h.hold = true
        try h.edit(file, "mine\n")
        let editing = h.editing!
        let save = Task { @MainActor in await editing.saved(file.id) }
        #expect(await eventually { h.isHolding })
        h.logins = ["b"]
        h.answerHeld(true)
        await save.value
        #expect(h.other.text(path) == "server text\n")
        #expect(h.lastNotice == .waiting("Not uploaded: web1 isn't connected", file: file.id))
        #expect(h.editing.hasUnsent(h.connection))
    }

    /// Gone before the OPEN went out: nothing was truncated, so the save just waits.
    @Test func sessionGoneBeforeTheWriteWaits() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.touch(path)
        h.hold = true
        try h.edit(file, "mine\n")
        let editing = h.editing!
        let save = Task { @MainActor in await editing.saved(file.id) }
        #expect(await eventually { h.isHolding })
        h.user.live = false // the session ends between the check and the write
        h.answerHeld(true)
        await save.value
        #expect(h.lastNotice == .waiting("Not uploaded: web1 isn't connected", file: file.id))
        #expect(h.user.files[path]?.0 == Data("server text\n".utf8))
        #expect(h.editing.hasUnsent(h.connection))
    }

    /// A failure after the OPEN truncated the file (disk full) must not read as "the server file is intact".
    @Test func failedWriteSaysServerMayBeIncomplete() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.failWrite = "disk full"
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(h.lastNotice == .failed("nginx.conf may be incomplete on web1: the upload was cut off", file: file.id, offerRoot: false))
        #expect(h.user.text(path) == "")
        #expect(h.editing.hasUnsent(h.connection))
    }

    /// The editor saves again while the upload runs: the server gets exactly the bytes that were hashed, and the
    /// newer save still counts as unsent rather than "Saved" over a prefix.
    @Test func uploadSendsTheHashedSnapshot() async throws {
        let h = Harness()
        let file = try await h.open()
        try h.edit(file, "mine\n")
        h.user.beforeWrite = { try? h.edit(file, "later, and longer\n") }
        await h.editing.saved(file.id)
        #expect(h.user.text(path) == "mine\n")
        #expect(h.editing.hasUnsent(h.connection))
    }

    /// xpnd's own partial write moved the mtime, so Retry rewrites without asking.
    @Test func retryAfterCutOffRewritesWithoutAsking() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.failWrite = "connection reset"
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        h.user.failWrite = nil
        await h.editing.retry(file.id)
        #expect(h.asked.isEmpty)
        #expect(h.user.text(path) == "mine\n")
        #expect(h.lastNotice == .saved("Saved nginx.conf to web1"))

        // Cleared by the upload: a later server change asks again.
        h.user.touch(path)
        try h.edit(file, "mine again\n")
        await h.editing.saved(file.id)
        #expect(h.asked.count == 1)
    }

    /// A Retry while disconnected must not hide that the server's file may be incomplete.
    /// Retry skips the question because the change is xpnd's own cut-off write, which only that machine had.
    @Test func retryOverAnotherLoginAsksFirst() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.failWrite = "cut off"
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        h.other.put(path, "theirs\n")
        h.logins = ["b"]
        h.answer = false
        await h.editing.retry(file.id)
        #expect(h.asked.count == 1)
        #expect(h.other.text(path) == "theirs\n")
    }

    @Test func retryWhileDisconnectedKeepsTheIncompleteWarning() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.failWrite = "connection reset"
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        h.user.failWrite = nil
        h.user.live = false
        await h.editing.retry(file.id)
        #expect(h.lastNotice == .waiting("nginx.conf may be incomplete on web1, and web1 isn't connected", file: file.id))

        h.user.live = true
        await h.editing.retry(file.id)
        #expect(h.user.text(path) == "mine\n")
        #expect(h.lastNotice == .saved("Saved nginx.conf to web1"))
    }

    @Test func revertedCopyStaysUnsentAfterCutOff() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.failWrite = "quota exceeded"
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        h.user.failWrite = nil
        try h.edit(file, "server text\n")
        #expect(h.editing.hasUnsent(h.connection))

        await h.editing.saved(file.id)
        #expect(h.user.text(path) == "server text\n")
        #expect(!h.editing.hasUnsent(h.connection))
    }

    /// Refused before the OPEN truncated anything (a read-only mount): nothing is damaged, so a later server change
    /// still asks.
    @Test func failureBeforeTheOpenLeavesNothingDamaged() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.failures["overwrite"] = .status(code: SFTPStatus.failure, message: "Read-only file system")
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(h.lastNotice == .failed("Not saved: nginx.conf on web1: Read-only file system", file: file.id, offerRoot: false))
        #expect(h.user.text(path) == "server text\n")

        h.user.failures = [:]
        h.user.put(path, "theirs\n")
        h.answer = false
        await h.editing.retry(file.id)
        #expect(h.asked.count == 1)
        #expect(h.user.text(path) == "theirs\n")
    }

    @Test func protocolErrorBeforeWriteSaysServerStoppedResponding() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.failures["stat"] = .protocolError("bad packet")
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(h.lastNotice == .failed("Not uploaded: web1 stopped responding properly", file: file.id, offerRoot: false))
        #expect(h.user.text(path) == "server text\n")
    }

    @Test func permissionDeniedOffersRoot() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.denied = [path]
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(h.lastNotice == .failed("Not saved: no permission to write nginx.conf on web1", file: file.id, offerRoot: true))
        #expect(h.user.text(path) == "server text\n")

        await h.editing.retry(file.id, asRoot: true)
        #expect(h.root.text(path) == "mine\n")
        #expect(h.editing.edited[file.id]?.asRoot == true)
        #expect(h.lastNotice == .saved("Saved nginx.conf to web1"))
    }

    /// The tab is plainly up: "isn't connected" would hide why, and the next save would try as root again.
    @Test func rootThatCantStartSaysWhy() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.denied = [path]
        h.rootError = .sudo("No sudo password set")
        try h.edit(file, "mine\n")
        await h.editing.retry(file.id, asRoot: true)
        #expect(h.lastNotice == .failed("Not saved: nginx.conf on web1: No sudo password set", file: file.id, offerRoot: true))
        #expect(h.editing.edited[file.id]?.asRoot == false)
        #expect(h.editing.hasUnsent(h.connection))
    }

    /// The network went, not sudo: the next save still goes as root.
    @Test func aStalledRootSaveStaysARootSave() async throws {
        let h = Harness()
        let file = try await h.open(asRoot: true)
        h.root.failures["stat"] = .closed("The server stopped answering.")
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(h.lastNotice == .waiting("Not uploaded: web1 isn't connected", file: file.id))
        #expect(h.editing.edited[file.id]?.asRoot == true)
        h.root.failures = [:]
        await h.editing.retry(file.id)
        #expect(h.root.text(path) == "mine\n")
    }

    @Test func permissionDeniedAsRootOffersNothing() async throws {
        let h = Harness()
        let file = try await h.open(asRoot: true)
        h.root.denied = [path]
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(h.lastNotice == .failed("Not saved: no permission to write nginx.conf on web1", file: file.id, offerRoot: false))
    }

    @Test func missingCopySkipsSave() async throws {
        let h = Harness()
        let file = try await h.open()
        try FileManager.default.removeItem(at: file.localURL)
        await h.editing.saved(file.id)
        #expect(h.notices.isEmpty)
        #expect(h.uploads(h.user) == 0)
        #expect(h.editing.edited[file.id] == file)

        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(h.user.text(path) == "mine\n")
    }

    @Test func savesForOneFileDoNotOverlap() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.touch(path)
        h.hold = true
        try h.edit(file, "mine\n")
        let editing = h.editing!
        let first = Task { @MainActor in await editing.saved(file.id) }
        #expect(await eventually { h.isHolding })
        await editing.saved(file.id)
        #expect(h.asked.count == 1)
        #expect(h.uploads(h.user) == 0)

        h.answerHeld(true)
        await first.value
        #expect(h.asked.count == 1)
        #expect(h.uploads(h.user) == 1)
        #expect(h.user.text(path) == "mine\n")
    }

    @Test func hasUnsentTracksFailedSaves() async throws {
        let h = Harness()
        let file = try await h.open()
        #expect(!h.editing.hasUnsent(h.connection))
        h.user.live = false
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(h.editing.hasUnsent(h.connection))
        #expect(!h.editing.hasUnsent(UUID()))

        h.user.live = true
        await h.editing.retry(file.id)
        #expect(!h.editing.hasUnsent(h.connection))
    }

    @Test func aCopyMovedAwayIsNotUnsent() async throws {
        let h = Harness()
        let file = try await h.open()
        h.user.live = false
        try h.edit(file, "mine\n")
        await h.editing.saved(file.id)
        #expect(h.editing.hasUnsent(h.connection))

        try FileManager.default.removeItem(at: file.localURL)
        #expect(!h.editing.hasUnsent(h.connection))
    }

    @Test func discardRemovesCopies() async throws {
        let h = Harness()
        h.user.put("/etc/hosts", "hosts\n")
        let file = try await h.open()
        try await h.editing.open("/etc/hosts", over: "a", connectionID: h.connection, connectionName: "web1", asRoot: false, editor: nil)
        #expect(h.editing.edited.count == 2)

        h.editing.discard(h.connection)
        #expect(h.editing.edited.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.localURL.path))
        #expect(!FileManager.default.fileExists(atPath: h.folder.appending(path: h.connection.uuidString).path))
        #expect(!h.editing.hasUnsent(h.connection))
    }

    /// A copy left by an earlier run isn't in `edited`, so nothing says whether it reached the server: it stays.
    @Test func discardKeepsAnEarlierRunsCopy() async throws {
        let h = Harness()
        let earlier = try EditFolder.newCopyURL(connectionID: h.connection, remoteName: "app.conf", root: h.folder)
        try Data("unsent\n".utf8).write(to: earlier)
        let file = try await h.open()

        h.editing.discard(h.connection)
        #expect(!FileManager.default.fileExists(atPath: file.localURL.path))
        #expect(FileManager.default.fileExists(atPath: earlier.path))
    }
}
