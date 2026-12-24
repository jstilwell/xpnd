import Foundation
import Testing
@testable import xpnd

@MainActor
struct FilesDrawerModelTests {
    @MainActor final class Harness {
        let user = FakeRemoteFiles()
        let root = FakeRemoteFiles()
        var shell: String?
        var shellDelay = Duration.zero
        var rootError: SFTPError?
        /// Each request connects again, as `FileSessions` replaces a closed session.
        var reconnects = false
        private(set) var requested: [Bool] = []

        func model(last: String? = nil) -> FilesDrawerModel {
            FilesDrawerModel(
                client: { [self] asRoot throws(SFTPError) -> any RemoteFiles in
                    requested.append(asRoot)
                    if asRoot, let rootError { throw rootError }
                    if reconnects { (asRoot ? root : user).live = true }
                    return asRoot ? root : user
                },
                shellFolder: { [self] in
                    try? await Task.sleep(for: shellDelay)
                    return shell
                },
                lastFolder: last)
        }
    }

    private func url(_ name: String, _ text: String = "x") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: file)
        return file
    }

    @Test func startsInShellFolderElseLastElseHome() async {
        let h = Harness()
        h.user.home = "/home/me"
        h.user.folder("/home/me")
        h.user.folder("/srv")
        h.user.folder("/var")

        h.shell = "/srv"
        let a = h.model(last: "/var")
        await a.start()
        #expect(a.path == "/srv")

        h.shell = nil
        let b = h.model(last: "/var")
        await b.start()
        #expect(b.path == "/var")

        h.shell = "/gone"
        let c = h.model(last: "/missing")
        await c.start()
        #expect(c.path == "/home/me")
        h.shell = "/gone"
        let d = h.model(last: "/var")
        await d.start()
        #expect(d.path == "/var")
    }

    @Test func sortsFoldersFirst() async {
        let h = Harness()
        h.user.folder("/d")
        h.user.put("/d/b.txt", "")
        h.user.put("/d/a10", "")
        h.user.put("/d/a2", "")
        h.user.folder("/d/zdir")
        h.user.folder("/d/.hidden")
        let m = h.model()
        await m.go(to: "/d")
        #expect(m.rows.map(\.entry.name) == [".hidden", "zdir", "a2", "a10", "b.txt"])
    }

    @Test func toggleInsertsChildrenAtDepth() async {
        let h = Harness()
        h.user.folder("/d")
        h.user.folder("/d/sub")
        h.user.put("/d/sub/f", "")
        h.user.put("/d/z", "")
        let m = h.model()
        await m.go(to: "/d")
        await m.toggle(m.rows[0])
        #expect(m.rows.map(\.path) == ["/d/sub", "/d/sub/f", "/d/z"])
        #expect(m.rows.map(\.depth) == [0, 1, 0])
        #expect(m.rows[0].expanded)
        await m.refresh()
        #expect(m.rows.map(\.path) == ["/d/sub", "/d/sub/f", "/d/z"])
        await m.toggle(m.rows[0])
        #expect(m.rows.map(\.path) == ["/d/sub", "/d/z"])
        #expect(!m.rows[0].expanded)
    }

    @Test func deleteRefusesNonEmptyFolder() async {
        let h = Harness()
        h.user.folder("/d")
        h.user.folder("/d/full")
        h.user.put("/d/full/f", "")
        h.user.folder("/d/empty")
        h.user.put("/d/file", "")
        let m = h.model()
        await m.go(to: "/d")
        await m.delete(m.rows.first { $0.path == "/d/full" }!)
        #expect(m.problem == "“full” isn't empty.")
        #expect(h.user.files["/d/full"] != nil)
        #expect(h.user.calls.contains("isEmpty /d/full") && !h.user.calls.contains("list /d/full"))
        await m.delete(m.rows.first { $0.path == "/d/empty" }!)
        await m.delete(m.rows.first { $0.path == "/d/file" }!)
        #expect(h.user.files["/d/empty"] == nil && h.user.files["/d/file"] == nil)
        #expect(m.problem == nil)
        #expect(m.rows.map(\.path) == ["/d/full"])
    }

    @Test func rootSwitchRelists() async {
        let h = Harness()
        h.user.folder("/d")
        h.root.folder("/d")
        h.root.put("/d/secret", "")
        let m = h.model()
        await m.go(to: "/d")
        #expect(m.rows.isEmpty)
        await m.setRoot(true)
        #expect(m.asRoot)
        #expect(m.rows.map(\.path) == ["/d/secret"])
        #expect(h.root.calls.contains("list /d"))
    }

    @Test func rootRefusedStaysInUserMode() async {
        let h = Harness()
        h.user.folder("/d")
        h.user.put("/d/f", "")
        h.rootError = .sudo("sudo: a password is required")
        let m = h.model()
        await m.go(to: "/d")
        await m.setRoot(true)
        #expect(!m.asRoot)
        #expect(m.problem != nil)
        #expect(m.rows.map(\.path) == ["/d/f"])
    }

    @Test func uploadRefusesFolders() async throws {
        let h = Harness()
        h.user.folder("/d")
        let m = h.model()
        await m.go(to: "/d")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        await m.upload([dir], into: "/d", replace: { _, _ in .replace })
        #expect(m.problem?.contains("Upload File…") == true)
        #expect(h.user.calls.filter { $0.hasPrefix("create") }.isEmpty)

        let file = try url("up.txt", "hello")
        await m.upload([file], into: "/d", replace: { _, _ in Issue.record("nothing to replace"); return .skip })
        #expect(h.user.text("/d/up.txt") == "hello")
        #expect(m.rows.map(\.path) == ["/d/up.txt"])
        #expect(m.problem == nil)
    }

    /// OpenSSH answers a taken name with a bare "Failure", and some servers replace the file.
    @Test func aTakenNameIsRefusedByName() async throws {
        let h = Harness()
        h.user.folder("/d")
        h.user.put("/d/a.txt", "a")
        h.user.put("/d/b.txt", "b")
        let m = h.model()
        await m.go(to: "/d")
        await m.rename(try #require(m.rows.first { $0.path == "/d/a.txt" }), to: "b.txt")
        #expect(m.problem == "“b.txt” already exists.")
        #expect(h.user.text("/d/a.txt") == "a" && h.user.text("/d/b.txt") == "b")
    }

    /// Closing the tab asks while this is true, whatever the settings say: a cut upload leaves half a file.
    @Test func anUploadShowsWhileItRuns() async throws {
        let h = Harness()
        h.user.folder("/d")
        h.user.put("/d/a.txt", "theirs")
        let m = h.model()
        await m.go(to: "/d")
        var during = false
        await m.upload([try url("a.txt", "mine")], into: "/d", replace: { [unowned m] _, _ in during = m.isUploading; return .skip })
        #expect(during)
        #expect(!m.isUploading)
    }

    @MainActor final class Answers {
        var asked: [String] = []
        var answer = FilesDrawerModel.ReplaceChoice.skip
        func ask(_ name: String, _ more: Bool) -> FilesDrawerModel.ReplaceChoice {
            asked.append("\(name)\(more ? " +" : "")")
            return answer
        }
    }

    @Test func uploadAsksBeforeReplacing() async throws {
        let h = Harness()
        h.user.folder("/d")
        h.user.put("/d/a.txt", "theirs")
        let m = h.model()
        await m.go(to: "/d")
        let answers = Answers()

        await m.upload([try url("a.txt", "mine")], into: "/d", replace: answers.ask)
        #expect(answers.asked == ["a.txt"])
        #expect(h.user.text("/d/a.txt") == "theirs")
        #expect(!h.user.calls.contains("create /d/a.txt"))

        answers.answer = .replace
        await m.upload([try url("a.txt", "mine")], into: "/d", replace: answers.ask)
        #expect(answers.asked == ["a.txt", "a.txt"])
        #expect(h.user.text("/d/a.txt") == "mine")
        #expect(m.problem == nil)
    }

    @Test func replaceAllAsksOnce() async throws {
        let h = Harness()
        h.user.folder("/d")
        h.user.put("/d/a", "old")
        h.user.put("/d/b", "old")
        let m = h.model()
        await m.go(to: "/d")
        let answers = Answers()
        answers.answer = .replaceAll
        await m.upload([try url("a", "new"), try url("new", "new"), try url("b", "new")], into: "/d", replace: answers.ask)
        #expect(answers.asked == ["a +"])
        #expect(h.user.text("/d/a") == "new" && h.user.text("/d/b") == "new" && h.user.text("/d/new") == "new")
    }

    /// Linux keeps "é" as one character and as "e" with an accent apart; Swift's == doesn't.
    @Test func namesThatOnlyLookAlikeAreTwoRows() async throws {
        let h = Harness()
        h.user.folder("/d")
        let one = "r\u{E9}sum\u{E9}.pdf", two = "re\u{301}sume\u{301}.pdf"
        h.user.listing = [one, two].map { SFTPEntry(name: $0, attributes: SFTPAttributes(size: 1, permissions: 0o100644)) }
        let m = h.model()
        await m.go(to: "/d")
        try #require(m.rows.count == 2)
        for row in m.rows {
            let picked = try #require(m.rows.first { $0.id == row.id })
            #expect(Array(picked.path.utf8) == Array(row.path.utf8))
        }
    }

    /// Finder names can arrive with accents split off, which Linux tools and people don't type.
    @Test func uploadsUseTheUsualFormOfAnAccent() async throws {
        let h = Harness()
        h.user.folder("/d")
        let m = h.model()
        await m.go(to: "/d")
        await m.upload([try url("re\u{301}.txt")], into: "/d", replace: { _, _ in .replace })
        let sent = try #require(h.user.calls.first { $0.hasPrefix("create") })
        #expect(Array(sent.utf8) == Array("create /d/r\u{E9}.txt".utf8))
    }

    /// Earlier versions sent the split form: sending the file again must find that one, not make its twin.
    @Test func anUploadReplacesTheLookAlikeAlreadyThere() async throws {
        let h = Harness()
        h.user.folder("/d")
        h.user.put("/d/re\u{301}.txt", "old")
        let m = h.model()
        await m.go(to: "/d")
        for (answer, creates) in [(FilesDrawerModel.ReplaceChoice.skip, 0), (.replaceAll, 1)] {
            let answers = Answers()
            answers.answer = answer
            await m.upload([try url("r\u{E9}.txt", "new")], into: "/d", replace: answers.ask)
            #expect(answers.asked.count == 1)
            let sent = h.user.calls.filter { $0.hasPrefix("create") }
            #expect(sent.count == creates)
            #expect(sent.allSatisfy { $0.utf8.elementsEqual("create /d/re\u{301}.txt".utf8) })
        }
    }

    @Test func aFolderEndingInASpaceOpens() async {
        let h = Harness()
        h.user.folder("/d")
        h.user.folder("/d/Reports ")
        h.user.folder("/d/Reports /old")
        let m = h.model()
        await m.go(to: "/d/Reports ")
        #expect(m.path == "/d/Reports ")
        await m.go(to: "/d/Reports /old")
        await m.up()
        #expect(m.path == "/d/Reports ")
        // Typed or pasted, the spaces around it are a slip.
        await m.go(typed: " /d ")
        #expect(m.path == "/d")
    }

    /// The server's disk fills during the first: the others were never tried, so they're named too.
    @Test func anUploadThatStopsNamesEveryFileNotSent() async throws {
        let h = Harness()
        h.user.folder("/d")
        h.user.failures["create"] = .incompleteWrite("no space")
        let m = h.model()
        await m.go(to: "/d")
        await m.upload([try url("a"), try url("b"), try url("c")], into: "/d", replace: { _, _ in .replace })
        #expect(h.user.calls.filter { $0.hasPrefix("create") }.count == 1)
        for name in ["“a”", "“b”", "“c”"] { #expect(m.problem?.contains(name) == true) }
    }

    @Test func aFileThisMacCantReadDoesntStopTheRestOrBlameTheServer() async throws {
        let h = Harness()
        h.user.folder("/d")
        let m = h.model()
        await m.go(to: "/d")
        await m.upload([URL(filePath: "/nonexistent/gone.txt"), try url("b")], into: "/d", replace: { _, _ in .replace })
        #expect(h.user.text("/d/b") == "x")
        #expect(m.problem == "Couldn't upload “gone.txt”: Couldn't read that file on this Mac.")
    }

    /// The idle sweep may close the session while the question is up; the next file's lookup needs a fresh one.
    @Test func skipGoesOnInAFreshSession() async throws {
        let h = Harness()
        h.reconnects = true
        h.user.folder("/d")
        h.user.put("/d/a", "old")
        let m = h.model()
        await m.go(to: "/d")
        await m.upload([try url("a"), try url("b")], into: "/d", replace: { _, _ in
            h.user.live = false // closed while asking
            return .skip
        })
        #expect(h.user.text("/d/a") == "old" && h.user.text("/d/b") == "x")
        #expect(m.problem == nil)
    }

    @Test func uploadKeepsGoingPastARefusedFile() async throws {
        let h = Harness()
        h.user.folder("/d")
        h.user.denied = ["/d/b"]
        let m = h.model()
        await m.go(to: "/d")
        await m.upload([try url("a"), try url("b"), try url("c")], into: "/d", replace: { _, _ in .replace })
        #expect(h.user.text("/d/a") == "x" && h.user.text("/d/c") == "x")
        #expect(m.rows.map(\.path) == ["/d/a", "/d/c"])
        #expect(m.problem == "Couldn't upload “b”: Permission denied.")
    }

    @Test func downloadReplacesOnlyWhenWhole() async throws {
        let h = Harness()
        h.user.folder("/d")
        h.user.put("/d/a.txt", "server")
        let m = h.model()
        await m.go(to: "/d")
        let row = try #require(m.rows.first)
        let target = try url("a.txt", "mine")
        await m.download(row, to: target)
        #expect(try String(contentsOf: target, encoding: .utf8) == "server")
        #expect(m.problem == nil)

        h.user.live = false
        try Data("mine".utf8).write(to: target)
        await m.download(row, to: target)
        #expect(try String(contentsOf: target, encoding: .utf8) == "mine")
        #expect(m.problem != nil)
    }

    @Test func sizeWarningAt10MB() {
        #expect(!FilesDrawerModel.needsSizeWarning(SFTPAttributes(size: 10_000_000)))
        #expect(FilesDrawerModel.needsSizeWarning(SFTPAttributes(size: 10_000_001)))
        #expect(!FilesDrawerModel.needsSizeWarning(SFTPAttributes()))
    }

    @Test func unusableNamesCantOpen() async {
        let h = Harness()
        h.user.folder("/d")
        h.user.put("/d/a\nb", "")
        h.user.put("/d/ok", "")
        let m = h.model()
        await m.go(to: "/d")
        #expect(m.rows.first { $0.entry.name == "a\nb" }?.isUsable == false)
        #expect(m.rows.first { $0.entry.name == "ok" }?.isUsable == true)
    }

    @Test func upGoesToParentAndStopsAtRoot() async {
        let h = Harness()
        h.user.folder("/a")
        h.user.folder("/a/b")
        let m = h.model()
        await m.go(to: "/a/b")
        await m.up()
        #expect(m.path == "/a")
        await m.up()
        #expect(m.path == "/")
        await m.up()
        #expect(m.path == "/")
    }

    @Test func failuresBecomePlainProblemsThatClear() async {
        let h = Harness()
        h.user.folder("/d")
        h.user.folder("/locked")
        h.user.denied = ["/locked"]
        let m = h.model()
        await m.go(to: "/d")
        await m.go(to: "/locked")
        #expect(m.problem == "Permission denied.")
        #expect(m.path == "/d")
        await m.go(to: "/nope")
        #expect(m.problem == "No such folder.")
        h.user.live = false
        await m.refresh()
        #expect(m.problem == "The connection is no longer up.")
        h.user.live = true
        await m.refresh()
        #expect(m.problem == nil)
    }

    @Test func newFolderAndRename() async {
        let h = Harness()
        h.user.folder("/d")
        h.user.put("/d/old", "")
        let m = h.model()
        await m.go(to: "/d")
        await m.newFolder(named: "made", in: "/d")
        await m.rename(m.rows.first { $0.path == "/d/old" }!, to: "new")
        #expect(m.rows.map(\.path) == ["/d/made", "/d/new"])
        await m.newFolder(named: "a/b", in: "/d")
        #expect(m.problem != nil)
        #expect(h.user.files["/d/a/b"] == nil)
    }

    @Test func staleToggleDoesNotOverwriteRefresh() async {
        let h = Harness()
        h.user.folder("/d")
        h.user.folder("/d/sub")
        h.user.put("/d/sub/f", "")
        let m = h.model()
        await m.go(to: "/d")
        let row = m.rows[0]
        async let toggled: Void = m.toggle(row)
        async let refreshed: Void = m.refresh()
        _ = await (toggled, refreshed)
        // Whatever order they finished in, each row's children appear once, under their folder.
        let ids = m.rows.map(\.path)
        #expect(ids == ["/d/sub"] || ids == ["/d/sub", "/d/sub/f"])
        #expect(m.rows[0].expanded == (ids.count == 2))
    }

    @Test func typedPathsAreResolved() async {
        let h = Harness()
        h.user.home = "/home/me"
        h.user.folder("/home/me")
        h.user.folder("/home/me/x")
        h.user.folder("/d")
        h.user.folder("/d/sub")
        h.user.put("/d/f", "")
        let m = h.model()
        await m.go(typed: "~/x")
        #expect(m.path == "/home/me/x")
        await m.go(typed: "~")
        #expect(m.path == "/home/me")
        await m.go(typed: "/d/")
        #expect(m.path == "/d")
        #expect(m.rows.map(\.path) == ["/d/sub", "/d/f"])
        await m.go(typed: "sub")
        #expect(m.path == "/d/sub")
        await m.up()
        #expect(m.path == "/d")
        await m.go(typed: "  ")
        #expect(m.path == "/d")
        #expect(m.problem == nil)
        await m.go(typed: "nope")
        #expect(m.path == "/d")
        #expect(m.problem == "No such folder.")
    }

    @Test func navigationDuringStartWins() async throws {
        let h = Harness()
        h.user.folder("/srv")
        h.user.folder("/mine")
        h.shell = "/srv"
        h.shellDelay = .milliseconds(300)
        let m = h.model(last: "/mine")
        async let started: Void = m.start()
        try await Task.sleep(for: .milliseconds(50))
        await m.go(to: "/mine")
        await started
        #expect(m.path == "/mine")
        #expect(!h.user.calls.contains("list /srv"))
    }

    @Test func doubleExpandInsertsOnce() async {
        let h = Harness()
        h.user.folder("/d")
        h.user.folder("/d/sub")
        h.user.put("/d/sub/f", "")
        let m = h.model()
        await m.go(to: "/d")
        let row = m.rows[0]
        h.user.listDelay = .milliseconds(50)
        async let a: Void = m.toggle(row)
        async let b: Void = m.toggle(row)
        _ = await (a, b)
        #expect(m.rows.map(\.path) == ["/d/sub", "/d/sub/f"])
    }
}
