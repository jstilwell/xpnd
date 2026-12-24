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
        #expect(try await !client.isEmpty(tmp.path))
        #expect(try await client.isEmpty(tmp.appending(path: "d").path))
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

        let attrs = try await client.overwrite(remote.path, data: Data("brand new".utf8))
        #expect(try Data(contentsOf: remote) == Data("brand new".utf8))
        #expect(attrs.size == 9)
        let mode = try FileManager.default.attributesOfItem(atPath: remote.path)[.posixPermissions] as? Int
        #expect(mode == 0o640)
        await client.close()
    }

    @Test func overwriteOfMissingFileFails() async throws {
        let tmp = try makeFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let (client, _) = try await connect()
        do {
            _ = try await client.overwrite(tmp.path + "/gone", data: Data("x".utf8))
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
        try FileManager.default.createDirectory(at: tmp.appending(path: "d"), withIntermediateDirectories: false)
        let (client, _) = try await connect()
        do {
            _ = try await client.overwrite(tmp.path + "/d", data: Data("x".utf8))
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
        let (client, _) = try await connect()
        await client.close()
        do {
            _ = try await client.overwrite(remote.path, data: Data("new".utf8))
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
            _ = try await client.overwrite(tmp.path + "/" + name, data: Data("new \(name)".utf8))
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
        await #expect(throws: SFTPError.cannotRead) { try await client.create(up.path + "-2", from: tmp.appending(path: "missing")) }
        let reversed = Data(bytes.reversed())
        let written = try await client.overwrite(up.path, data: reversed)
        #expect(try Data(contentsOf: up) == reversed)
        #expect(written.size == 200_000)
        await client.close()
    }

    /// Several windows of requests each way, against the Mac's own sftp-server.
    @Test func manyWindowsKeepEveryByteInPlace() async throws {
        let tmp = try makeFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let bytes = Data((0 ..< 3_300_001).map { UInt8(truncatingIfNeeded: ($0 &* 31) ^ ($0 >> 13)) })
        try bytes.write(to: tmp.appending(path: "big"))
        let (client, _) = try await connect()
        _ = try await client.download(tmp.path + "/big", to: tmp.appending(path: "copy"))
        #expect(try Data(contentsOf: tmp.appending(path: "copy")) == bytes)
        try await client.create(tmp.path + "/up", from: tmp.appending(path: "copy"))
        #expect(try Data(contentsOf: tmp.appending(path: "up")) == bytes)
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

    @Test func renamingOntoAFileLeavesBothAsTheyWere() async throws {
        let tmp = try makeFolder()
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("a".utf8).write(to: tmp.appending(path: "a"))
        try Data("b".utf8).write(to: tmp.appending(path: "b"))
        let (client, _) = try await connect()
        await #expect(throws: SFTPError.status(code: SFTPStatus.failure, message: "Failure")) {
            try await client.rename(tmp.path + "/a", to: tmp.path + "/b")
        }
        #expect(try String(contentsOf: tmp.appending(path: "a"), encoding: .utf8) == "a")
        #expect(try String(contentsOf: tmp.appending(path: "b"), encoding: .utf8) == "b")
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

    /// A reader parked at the buffer limit is let go by `close()`, and nothing buffered is handed out after it.
    @Test func closeReleasesAParkedReader() async throws {
        let process = try SFTPProcess(executable: URL(filePath: "/usr/bin/yes"), arguments: [])
        for _ in 0 ..< 3000 where process.bufferedStdoutBytes <= SFTPProcess.stdoutLimit {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(process.bufferedStdoutBytes > SFTPProcess.stdoutLimit)
        process.close()
        #expect(process.bufferedStdoutBytes == 0)
        #expect(try await process.read().isEmpty)
    }

    /// A dead link leaves ssh not reading: the write into its full pipe has to end when the session closes.
    @Test func closeReleasesABlockedWrite() async throws {
        let process = try SFTPProcess(executable: URL(filePath: "/bin/sleep"), arguments: ["60"])
        let write = Task { try await process.write(Data(count: 1_000_000)) }
        try await Task.sleep(for: .milliseconds(200))
        process.close()
        await #expect(throws: SFTPError.self) { try await write.value }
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

/// A server that answers each request with whatever `respond` gives for its type (3 OPEN, 5 READ, 8 FSTAT, 11 OPENDIR,
/// 12 READDIR, ...), its id, and how many of that type came before it. Records the request types in order.
private final class ScriptedServer: SFTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var seen: [UInt8: Int] = [:]
    private(set) var types: [UInt8] = []
    /// Every request as written.
    private(set) var packets: [Data] = []
    /// The most requests written with no read in between: how many the client had in flight at once.
    private(set) var mostInFlight = 0
    private var inFlight = 0
    /// Answers a READ by its offset and length, in place of `respond`; no bytes is the end of the file.
    var read: (@Sendable (Int, Int) -> [UInt8])?
    private let respond: @Sendable (UInt8, UInt32, Int) -> Data

    init(_ respond: @escaping @Sendable (UInt8, UInt32, Int) -> Data) { self.respond = respond }

    func write(_ data: Data) async throws(SFTPError) {
        let bytes = [UInt8](data)
        let type = bytes[4]
        let id = bytes[5 ..< 9].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        lock.withLock {
            types.append(type)
            packets.append(data)
            inFlight += 1
            mostInFlight = max(mostInFlight, inFlight)
            let count = seen[type, default: 0]
            seen[type] = count + 1
            if type == 5, let read {
                let place = bytes.suffix(12).map(Int.init)
                let found = read(place[0 ..< 8].reduce(0) { $0 << 8 | $1 }, place[8 ..< 12].reduce(0) { $0 << 8 | $1 })
                out += found.isEmpty ? Self.status(id, SFTPStatus.eof) : Self.data(id, found)
                return
            }
            out += type == 1 ? Self.packet([2] + Self.u32(3)) : respond(type, id, count)
        }
    }

    func read() async throws(SFTPError) -> Data { lock.withLock { defer { out = Data(); inFlight = 0 }; return out } }
    func close() {}

    static func u32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
    static func packet(_ body: [UInt8]) -> Data { Data(u32(UInt32(body.count)) + body) }
    static func status(_ id: UInt32, _ code: UInt32) -> Data { packet([101] + u32(id) + u32(code) + u32(0) + u32(0)) }
    static func handle(_ id: UInt32) -> Data { packet([102] + u32(id) + u32(1) + [7]) }
    static func data(_ id: UInt32, _ bytes: [UInt8]) -> Data { packet([103] + u32(id) + u32(UInt32(bytes.count)) + bytes) }
    static func attrs(_ id: UInt32) -> Data { packet([105] + u32(id) + u32(0)) }
    /// ATTRS carrying only the size (flag 0x1).
    static func attrs(_ id: UInt32, size: Int) -> Data { packet([105] + u32(id) + u32(1) + u32(0) + u32(UInt32(size))) }
    /// ATTRS carrying only permissions (flag 0x4): `mode` holds the file type bits.
    static func attrs(_ id: UInt32, mode: UInt32) -> Data { packet([105] + u32(id) + u32(4) + u32(mode)) }
    /// NAME with each entry's permissions (flag 0x4) only, and an empty long name.
    static func names(_ id: UInt32, _ entries: [(String, UInt32)]) -> Data {
        packet([104] + u32(id) + u32(UInt32(entries.count)) + entries.flatMap { name, mode in
            u32(UInt32(name.utf8.count)) + Array(name.utf8) + u32(0) + u32(4) + u32(mode)
        })
    }
}

/// A server that answers the handshake, then never again: its read, or with `stallsWrites` a write, waits until `close`.
private final class SilentServer: SFTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var closed = false
    private let stallsWrites: Bool

    init(stallsWrites: Bool = false) { self.stallsWrites = stallsWrites }

    func write(_ data: Data) async throws(SFTPError) {
        if data[data.startIndex + 4] == 1 { return lock.withLock { out += ScriptedServer.packet([2] + ScriptedServer.u32(3)) } }
        guard stallsWrites else { return }
        while !lock.withLock({ closed }) { try? await Task.sleep(for: .milliseconds(10)) }
        throw .closed("")
    }

    func read() async throws(SFTPError) -> Data {
        while true {
            let (data, ended) = lock.withLock { () -> (Data, Bool) in defer { out = Data() }; return (out, closed) }
            if !data.isEmpty || ended { return data }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func close() { lock.withLock { closed = true } }
}

@Suite struct SFTPClientReplyTests {
    private func download(_ server: ScriptedServer) async throws -> (SFTPAttributes, URL) {
        let url = FileManager.default.temporaryDirectory.appending(path: "xpnd-scripted-\(UUID().uuidString)")
        let client = try await SFTPClient(transport: server)
        return (try await client.download("/f", to: url), url)
    }

    /// Anything but DATA or STATUS(EOF) is a broken reply, never the end of a (then truncated) file.
    @Test func downloadRefusesAnUnexpectedReply() async throws {
        let server = ScriptedServer { type, id, count in
            switch type {
            case 3: ScriptedServer.handle(id)
            case 5: count == 0 ? ScriptedServer.data(id, [1, 2, 3]) : ScriptedServer.attrs(id)
            case 8: ScriptedServer.attrs(id)
            default: ScriptedServer.status(id, SFTPStatus.ok)
            }
        }
        await #expect(throws: SFTPError.protocolError("expected DATA")) { _ = try await download(server) }
    }

    /// An empty DATA would never advance the offset.
    @Test func downloadRefusesEmptyData() async throws {
        let server = ScriptedServer { type, id, count in
            switch type {
            case 3: ScriptedServer.handle(id)
            case 5: count < 5 ? ScriptedServer.data(id, []) : ScriptedServer.status(id, SFTPStatus.eof) // bounded for RED
            case 8: ScriptedServer.attrs(id)
            default: ScriptedServer.status(id, SFTPStatus.ok)
            }
        }
        await #expect(throws: SFTPError.protocolError("expected DATA")) { _ = try await download(server) }
    }

    /// The baseline is taken before the bytes are read, so a change during the download shows at the next save.
    @Test func downloadTakesTheBaselineBeforeReading() async throws {
        let server = ScriptedServer { type, id, count in
            switch type {
            case 3: ScriptedServer.handle(id)
            case 5: count == 0 ? ScriptedServer.data(id, [1]) : ScriptedServer.status(id, SFTPStatus.eof)
            case 8: ScriptedServer.attrs(id)
            default: ScriptedServer.status(id, SFTPStatus.ok)
            }
        }
        let (_, url) = try await download(server)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try Data(contentsOf: url) == Data([1]))
        #expect(server.types == [1, 3, 8, 5, 5, 4])
    }

    /// READs ask for `readLength`, whose reply fits a packet, and a short answer carries on from where it ended.
    @Test func downloadReadsLargeChunksAndAcceptsShortOnes() async throws {
        #expect(9 + SFTPClient.readLength <= SFTPFramer.maxPacket)
        let server = ScriptedServer { type, id, count in
            switch type {
            case 3: ScriptedServer.handle(id)
            case 5: count < 2 ? ScriptedServer.data(id, [UInt8](repeating: UInt8(count), count: 1000)) : ScriptedServer.status(id, SFTPStatus.eof)
            case 8: ScriptedServer.attrs(id)
            default: ScriptedServer.status(id, SFTPStatus.ok)
            }
        }
        let (_, url) = try await download(server)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try Data(contentsOf: url) == Data(repeating: 0, count: 1000) + Data(repeating: 1, count: 1000))
        // A READ's body ends with the 8-byte offset and the 4-byte length.
        let reads = server.packets.filter { $0[$0.startIndex + 4] == 5 }.map { [UInt8]($0.suffix(12)) }
        let offsets = reads.map { $0[0 ..< 8].reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
        #expect(offsets == [0, 1000, 2000])
        #expect(reads.allSatisfy { $0[8 ..< 12].reduce(0) { $0 << 8 | Int($1) } == SFTPClient.readLength })
    }

    /// One round trip per window, not per 32 KiB: over a 100 ms link that was 300 KB a second at best.
    @Test func writesArePipelined() async throws {
        let server = ScriptedServer { type, id, _ in
            switch type {
            case 3: ScriptedServer.handle(id)
            case 8: ScriptedServer.attrs(id)
            default: ScriptedServer.status(id, SFTPStatus.ok)
            }
        }
        let client = try await SFTPClient(transport: server)
        _ = try await client.overwrite("/f", data: Data(count: 32768 * 70 + 5))
        #expect(server.types.filter { $0 == 6 }.count == 71)
        #expect(server.mostInFlight == SFTPClient.writeWindow)
        #expect(server.types.suffix(2) == [8, 4])
    }

    /// Every reply of a refused window is read, so the session stays in step for the next request.
    @Test func aRefusedWindowLeavesTheSessionInStep() async throws {
        let server = ScriptedServer { type, id, count in
            switch type {
            case 3: ScriptedServer.handle(id)
            case 6: ScriptedServer.status(id, count == 2 ? SFTPStatus.failure : SFTPStatus.ok)
            case 17: ScriptedServer.attrs(id, mode: 0o040755)
            default: ScriptedServer.status(id, SFTPStatus.ok)
            }
        }
        let client = try await SFTPClient(transport: server)
        await #expect(throws: SFTPError.incompleteWrite("")) { _ = try await client.overwrite("/f", data: Data(count: 32768 * 5)) }
        #expect(await !client.isBroken)
        #expect(try await client.stat("/d").isDirectory)
    }

    /// OpenSSH before 8.x sends at most 64 KiB whatever is asked: the reads after a short one were for the wrong places.
    @Test func pipelinedReadsSurviveAServerThatSendsLess() async throws {
        let bytes = (0 ..< 1_500_000).map { UInt8(truncatingIfNeeded: ($0 &* 7) ^ ($0 >> 11)) }
        let server = ScriptedServer { type, id, _ in
            switch type {
            case 3: ScriptedServer.handle(id)
            case 8: ScriptedServer.attrs(id, size: bytes.count)
            default: ScriptedServer.status(id, SFTPStatus.ok)
            }
        }
        server.read = { offset, length in Array(bytes.dropFirst(offset).prefix(min(length, 65536))) }
        let (_, url) = try await download(server)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try Data(contentsOf: url) == Data(bytes))
        #expect(server.mostInFlight == SFTPClient.readWindow)
        #expect(server.types.filter { $0 == 5 }.count < 40) // 23 pieces, one window wasted, and the end
    }

    @Test func listRefusesAnUnexpectedReply() async throws {
        let server = ScriptedServer { type, id, _ in
            switch type {
            case 11: ScriptedServer.handle(id)
            case 12: ScriptedServer.attrs(id)
            default: ScriptedServer.status(id, SFTPStatus.ok)
            }
        }
        let client = try await SFTPClient(transport: server)
        await #expect(throws: SFTPError.protocolError("expected NAME")) { _ = try await client.list("/") }
    }

    /// Symlink targets are asked for in windows, not one round trip each; a dangling link keeps its own attributes
    /// and leaves the others and the session alone.
    @Test func symlinkTargetsArePipelined() async throws {
        let links = (0 ..< 150).map { ("l\($0)", UInt32(0o120777)) }
        let server = ScriptedServer { type, id, count in
            switch type {
            case 11: ScriptedServer.handle(id)
            case 12: count == 0 ? ScriptedServer.names(id, [(".", 0o040755)] + links) : ScriptedServer.status(id, SFTPStatus.eof)
            case 17: count == 70 ? ScriptedServer.status(id, SFTPStatus.noSuchFile) : ScriptedServer.attrs(id, mode: 0o040755)
            default: ScriptedServer.status(id, SFTPStatus.ok)
            }
        }
        let client = try await SFTPClient(transport: server)
        let entries = try await client.list("/d")
        #expect(entries.map(\.name) == links.map(\.0))
        #expect(entries.filter { $0.attributes.isDirectory && $0.attributes.isSymlink }.count == 149)
        #expect(entries[70].attributes == SFTPAttributes(permissions: 0o120777))
        #expect(server.types.filter { $0 == 17 }.count == 150)
        #expect(server.mostInFlight == SFTPClient.statWindow)
        #expect(await !client.isBroken)
        // The session still answers in step after the windows.
        #expect(try await client.stat("/d").isDirectory)
    }

    /// Stops at the first READDIR batch with a real name, and always closes the folder.
    @Test func isEmptyReadsOnlyWhatItNeeds() async throws {
        let full = ScriptedServer { type, id, count in
            switch type {
            case 11: ScriptedServer.handle(id)
            case 12: ScriptedServer.names(id, count == 0 ? [(".", 0o040755), ("..", 0o040755)] : [("f\(count)", 0o100644)])
            default: ScriptedServer.status(id, SFTPStatus.ok)
            }
        }
        #expect(try await !SFTPClient(transport: full).isEmpty("/d"))
        #expect(full.types == [1, 11, 12, 12, 4])
        let empty = ScriptedServer { type, id, count in
            switch type {
            case 11: ScriptedServer.handle(id)
            case 12: count == 0 ? ScriptedServer.names(id, [(".", 0o040755), ("..", 0o040755)]) : ScriptedServer.status(id, SFTPStatus.eof)
            default: ScriptedServer.status(id, SFTPStatus.ok)
            }
        }
        #expect(try await SFTPClient(transport: empty).isEmpty("/d"))
        #expect(empty.types == [1, 11, 12, 12, 4])
    }
}

@Suite struct SFTPClientSafetyTests {
    /// A device such as /dev/zero would stream forever into the Mac's disk.
    @Test func downloadRefusesADevice() async throws {
        let server = ScriptedServer { type, id, _ in
            switch type {
            case 3: ScriptedServer.handle(id)
            case 8: ScriptedServer.attrs(id, mode: 0o020666)
            case 5: ScriptedServer.data(id, [0])
            default: ScriptedServer.status(id, SFTPStatus.ok)
            }
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "xpnd-scripted-\(UUID().uuidString)")
        let client = try await SFTPClient(transport: server)
        await #expect(throws: SFTPError.status(code: SFTPStatus.failure, message: "only regular files can be opened")) {
            _ = try await client.download("/dev/zero", to: url)
        }
        #expect(!server.types.contains(5))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func fileTypeComesFromPermissions() {
        #expect(SFTPAttributes(permissions: 0o100644).isFile)
        #expect(SFTPAttributes().isFile)
        #expect(!SFTPAttributes(permissions: 0o020666).isFile)
        #expect(!SFTPAttributes(permissions: 0o010644).isFile)
        #expect(!SFTPAttributes(permissions: 0o040755).isFile)
    }

    @Test func aSilentServerTimesOut() async throws {
        let server = SilentServer()
        let client = try await SFTPClient(transport: server, replyTimeout: .milliseconds(200))
        await #expect(throws: SFTPError.closed("The server stopped answering.")) { _ = try await client.realpath("/") }
        #expect(await client.isBroken)
    }

    @Test func aStalledWriteTimesOut() async throws {
        let client = try await SFTPClient(transport: SilentServer(stallsWrites: true), replyTimeout: .milliseconds(200))
        await #expect(throws: SFTPError.closed("The server stopped answering.")) { try await client.makeFolder("/d") }
        #expect(await client.isBroken)
    }

    /// The OPEN truncated the server file, so a refused WRITE leaves it partial: that's never a plain status.
    @Test func writeRefusedAfterOpenIsIncomplete() async throws {
        let server = ScriptedServer { type, id, _ in
            switch type {
            case 3: ScriptedServer.handle(id)
            case 6: ScriptedServer.status(id, SFTPStatus.failure)
            default: ScriptedServer.status(id, SFTPStatus.ok)
            }
        }
        let client = try await SFTPClient(transport: server)
        await #expect(throws: SFTPError.incompleteWrite("")) { _ = try await client.overwrite("/f", data: Data([1])) }
    }

    @Test func anIdleSessionCloses() async throws {
        let server = ScriptedServer { _, id, _ in ScriptedServer.status(id, SFTPStatus.ok) }
        let client = try await SFTPClient(transport: server)
        try await client.makeFolder("/d")
        #expect(await !client.closeIfIdle(after: .seconds(60)))
        #expect(await !client.isBroken)
        #expect(await client.touch())
        #expect(await client.closeIfIdle(after: .zero))
        #expect(await !client.touch()) // so nobody is handed a session the sweep just closed
        #expect(await client.isBroken)
    }

    @Test func aReplyForAnotherRequestIsRefused() async throws {
        let server = ScriptedServer { _, id, _ in ScriptedServer.status(id + 1, SFTPStatus.ok) }
        let client = try await SFTPClient(transport: server)
        await #expect(throws: SFTPError.protocolError("reply id 2, expected 1")) { try await client.makeFolder("/d") }
        #expect(await client.isBroken)
    }
}

private extension SFTPError {
    var statusMessage: String { if case .status(_, let m) = self { m } else { "" } }
}
