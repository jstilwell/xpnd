import Foundation
import Testing
@testable import xpnd

@Suite struct SFTPClientTests {
    private func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "xpnd-sftp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func connect() async throws -> (SFTPClient, SFTPProcess) {
        let process = try SFTPProcess(executable: URL(filePath: "/usr/libexec/sftp-server"), arguments: [])
        return (try await SFTPClient(transport: process), process)
    }

    @Test func cancelledRequestLeavesClientUsable() async throws {
        let (client, _) = try await connect()
        let cancelled = Task { try await client.realpath("/tmp") }
        cancelled.cancel()
        _ = try? await cancelled.value
        let root = try await client.realpath("/")
        #expect(root == "/")
        await client.close()
    }

    @Test func listsFolderWithoutDots() async throws {
        let tmp = try makeFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("x".utf8).write(to: tmp.appending(path: "a.txt"))
        try FileManager.default.createDirectory(at: tmp.appending(path: "d"), withIntermediateDirectories: false)
        let (client, _) = try await connect()
        let entries = try await client.list(tmp.path)
        #expect(entries.map(\.name).sorted() == ["a.txt", "d"])
        #expect(entries.first { $0.name == "d" }?.attributes.isDirectory == true)
        await client.close()
    }

    @Test func listKeepsSymlinkWithTargetAttributes() async throws {
        let tmp = try makeFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp.appending(path: "d"), withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(atPath: tmp.appending(path: "link").path, withDestinationPath: "d")
        let (client, _) = try await connect()
        let link = try await client.list(tmp.path).first { $0.name == "link" }
        #expect(link?.attributes.isSymlink == true)
        #expect(link?.attributes.isDirectory == true)
        await client.close()
    }

    @Test func downloadThenOverwriteKeepsMode() async throws {
        let tmp = try makeFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let remote = tmp.appending(path: "a.txt")
        try Data("old".utf8).write(to: remote)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: remote.path)
        let (client, _) = try await connect()
        let local = tmp.appending(path: "local-copy")
        _ = try await client.download(remote.path, to: local)
        #expect(try Data(contentsOf: local) == Data("old".utf8))
        let localMode = try FileManager.default.attributesOfItem(atPath: local.path)[.posixPermissions] as? Int
        #expect(localMode == 0o600)
        await #expect(throws: SFTPError.self) { _ = try await client.download(remote.path, to: local) }

        try Data("brand new".utf8).write(to: local)
        let attrs = try await client.overwrite(remote.path, from: local)
        #expect(try Data(contentsOf: remote) == Data("brand new".utf8))
        #expect(attrs.size == 9)
        let mode = try FileManager.default.attributesOfItem(atPath: remote.path)[.posixPermissions] as? Int
        #expect(mode == 0o640)
        await client.close()
    }

    @Test func overwriteOfMissingFileFails() async throws {
        let tmp = try makeFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let local = tmp.appending(path: "local")
        try Data("x".utf8).write(to: local)
        let (client, _) = try await connect()
        do {
            _ = try await client.overwrite(tmp.path + "/gone", from: local)
            Issue.record("expected a failure")
        } catch {
            #expect(error == .status(code: SFTPStatus.noSuchFile, message: error.statusMessage))
        }
        #expect(!FileManager.default.fileExists(atPath: tmp.path + "/gone"))
        #expect(await !client.isBroken) // a refusal leaves the session usable
        await client.close()
    }

    /// A refused OPEN truncates nothing, so it stays a plain status, never `.incompleteWrite`.
    @Test func overwriteRefusedAtOpenIsAStatus() async throws {
        let tmp = try makeFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let local = tmp.appending(path: "local")
        try Data("x".utf8).write(to: local)
        try FileManager.default.createDirectory(at: tmp.appending(path: "d"), withIntermediateDirectories: false)
        let (client, _) = try await connect()
        do {
            _ = try await client.overwrite(tmp.path + "/d", from: local)
            Issue.record("expected a failure")
        } catch {
            guard case .status = error else { Issue.record("expected .status, got \(error)"); return }
        }
        await client.close()
    }

    /// The OPEN never went out, so nothing was truncated: a plain `.closed`, never `.incompleteWrite`.
    @Test func overwriteAfterCloseIsClosed() async throws {
        let tmp = try makeFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let remote = tmp.appending(path: "a.txt")
        try Data("old".utf8).write(to: remote)
        let local = tmp.appending(path: "local")
        try Data("new".utf8).write(to: local)
        let (client, _) = try await connect()
        await client.close()
        do {
            _ = try await client.overwrite(remote.path, from: local)
            Issue.record("expected a failure")
        } catch {
            guard case .closed = error else { Issue.record("expected .closed, got \(error)"); return }
        }
        #expect(try Data(contentsOf: remote) == Data("old".utf8))
    }

    @Test func oddNamesRoundTrip() async throws {
        let tmp = try makeFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let names = ["my file.txt", "ünï.conf", "-rf"]
        for name in names { try Data(name.utf8).write(to: tmp.appending(path: name)) }
        let (client, _) = try await connect()
        let listed = try await client.list(tmp.path).map(\.name)
        #expect(Set(listed) == Set(names))
        let work = try makeFolder()
        defer { try? FileManager.default.removeItem(at: work) }
        for name in names {
            let local = work.appending(path: "copy")
            _ = try await client.download(tmp.path + "/" + name, to: local)
            #expect(try Data(contentsOf: local) == Data(name.utf8))
            try Data("new \(name)".utf8).write(to: local)
            _ = try await client.overwrite(tmp.path + "/" + name, from: local)
            #expect(try Data(contentsOf: tmp.appending(path: name)) == Data("new \(name)".utf8))
            try FileManager.default.removeItem(at: local)
        }
        await client.close()
    }

    @Test func largeFileChunks() async throws {
        let tmp = try makeFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let bytes = Data((0 ..< 200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try bytes.write(to: tmp.appending(path: "big"))
        let (client, _) = try await connect()
        let local = tmp.appending(path: "big-copy")
        let attrs = try await client.download(tmp.path + "/big", to: local)
        #expect(try Data(contentsOf: local) == bytes)
        #expect(attrs.size == 200_000)
        let up = tmp.appending(path: "big-up")
        try await client.create(up.path, from: local)
        #expect(try Data(contentsOf: up) == bytes)
        await client.close()
    }

    @Test func folderAndRenameAndRemove() async throws {
        let tmp = try makeFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let (client, _) = try await connect()
        try await client.makeFolder(tmp.path + "/d")
        try await client.rename(tmp.path + "/d", to: tmp.path + "/e")
        try await client.removeFolder(tmp.path + "/e")
        #expect(!FileManager.default.fileExists(atPath: tmp.path + "/e"))
        await client.close()
    }

    @Test func concurrentCallsAreSerialized() async throws {
        let tmp = try makeFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("x".utf8).write(to: tmp.appending(path: "a.txt"))
        let (client, _) = try await connect()
        async let one = client.stat(tmp.path)
        async let two = client.stat(tmp.path + "/a.txt")
        async let three = client.list(tmp.path)
        let (a, b, c) = try await (one, two, three)
        #expect(a.isDirectory)
        #expect(b.size == 1)
        #expect(c.count == 1)
        await client.close()
    }

    @Test func unreadStdoutStaysBounded() async throws {
        let process = try SFTPProcess(executable: URL(filePath: "/usr/bin/yes"), arguments: [])
        defer { process.close() }
        try await Task.sleep(for: .seconds(1))
        #expect(process.bufferedStdoutBytes <= SFTPProcess.stdoutLimit + 65536)
        #expect(process.bufferedStdoutBytes > 0)
        // Reading frees room, and the stream carries on.
        let first = try await process.read()
        #expect(!first.isEmpty)
    }

    @Test func serverExitBecomesClosed() async throws {
        let tmp = try makeFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let (client, process) = try await connect()
        process.close()
        do {
            _ = try await client.stat(tmp.path)
            Issue.record("expected a failure")
        } catch {
            guard case .closed = error else { Issue.record("expected .closed, got \(error)"); return }
        }
        #expect(await client.isBroken)
    }
}

private extension SFTPError {
    var statusMessage: String { if case .status(_, let m) = self { m } else { "" } }
}
