import Darwin
import Foundation

/// Bytes to and from an sftp server. `read` returns empty `Data` at end of stream.
protocol SFTPTransport: AnyObject, Sendable {
    func write(_ data: Data) async throws(SFTPError)
    func read() async throws(SFTPError) -> Data
    func close()
}

/// A remote file system as the Files drawer sees it.
protocol RemoteFiles: AnyObject, Sendable {
    func realpath(_ path: String) async throws(SFTPError) -> String
    /// Without `.` and `..`. A symlink entry carries its target's attributes and keeps `isSymlink`.
    func list(_ path: String) async throws(SFTPError) -> [SFTPEntry]
    /// Whether the folder holds anything but `.` and `..`, without reading all of a full one.
    func isEmpty(_ path: String) async throws(SFTPError) -> Bool
    func stat(_ path: String) async throws(SFTPError) -> SFTPAttributes
    /// `to` must not exist; it is created 0600.
    func download(_ path: String, to: URL) async throws(SFTPError) -> SFTPAttributes
    /// Writes exactly `data`. Opens WRITE|TRUNC without CREAT, so a vanished file fails instead of being recreated.
    func overwrite(_ path: String, data: Data) async throws(SFTPError) -> SFTPAttributes
    func create(_ path: String, from: URL) async throws(SFTPError)
    func makeFolder(_ path: String) async throws(SFTPError)
    func remove(_ path: String) async throws(SFTPError)
    func removeFolder(_ path: String) async throws(SFTPError)
    func rename(_ path: String, to: String) async throws(SFTPError)
}

/// Chunks from a reader thread, handed to one consumer at a time; empty `Data` once the stream has ended.
/// With `backpressure` the thread stops reading while `limit` bytes wait unconsumed, so a full pipe throttles the
/// server; without it the oldest chunks are dropped instead (stderr, which nobody may be reading).
private final class ChunkReader: @unchecked Sendable {
    private let cond = NSCondition()
    private var chunks: [Data] = []
    private var buffered = 0
    private var finished = false
    private var stopped = false
    private var waiter: CheckedContinuation<Data, Never>?
    private let limit: Int
    private let backpressure: Bool

    init(_ handle: FileHandle, limit: Int, backpressure: Bool, onChunk: (@Sendable (Data) -> Void)? = nil) {
        self.limit = limit
        self.backpressure = backpressure
        Thread.detachNewThread { [self] in
            // read(2), not FileHandle.read(upToCount:), which waits for a full buffer.
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                if backpressure { waitForRoom() }
                let n = Darwin.read(handle.fileDescriptor, &buffer, buffer.count)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { break }
                let chunk = Data(buffer[0 ..< n])
                onChunk?(chunk)
                push(chunk)
            }
            push(nil)
        }
    }

    var bufferedBytes: Int { cond.lock(); defer { cond.unlock() }; return buffered }
    /// True once the stream has ended, every chunk passed to `onChunk` by then.
    var hasEnded: Bool { cond.lock(); defer { cond.unlock() }; return finished }

    private func waitForRoom() {
        cond.lock()
        while buffered > limit { cond.wait() }
        cond.unlock()
    }

    private func push(_ chunk: Data?) {
        cond.lock()
        if stopped {
            if chunk == nil { finished = true }
        } else if let chunk {
            chunks.append(chunk)
            buffered += chunk.count
            while !backpressure, buffered > limit, chunks.count > 1 { buffered -= chunks.removeFirst().count }
        } else { finished = true }
        let ready = waiter.flatMap { w in take().map { (w, $0) } }
        if ready != nil { waiter = nil }
        cond.unlock()
        if let (w, out) = ready { w.resume(returning: out) }
    }

    /// Caller holds the lock.
    private func take() -> Data? {
        if !chunks.isEmpty {
            let chunk = chunks.removeFirst()
            buffered -= chunk.count
            cond.broadcast()
            return chunk
        }
        return finished || stopped ? Data() : nil
    }

    /// Not cancellable: a request's reply must be read, or every later reply is off by one.
    func next() async -> Data {
        await withCheckedContinuation { cont in
            cond.lock()
            if let out = take() { cond.unlock(); cont.resume(returning: out) }
            else if waiter != nil { cond.unlock(); cont.resume(returning: Data()) } // one consumer only: never overwrite
            else { waiter = cont; cond.unlock() }
        }
    }

    /// From now on `next()` returns empty `Data`, the current waiter included, and new chunks are dropped.
    func stop() {
        cond.lock()
        stopped = true
        chunks = []
        buffered = 0
        cond.broadcast()
        let w = waiter
        waiter = nil
        cond.unlock()
        w?.resume(returning: Data())
    }
}

private final class TailBox: @unchecked Sendable {
    private let lock = NSLock()
    private var tail = Data()
    func keep(_ chunk: Data) { lock.lock(); tail = Data((tail + chunk).suffix(4096)); lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: tail, as: UTF8.self) }
}

/// `sftp-server` (or `ssh … -s sftp`) as a child process. Arguments go straight to the executable, never a shell.
final class SFTPProcess: SFTPTransport, @unchecked Sendable {
    private let process = Process()
    private let stdin = Pipe()
    /// Read once: `fileDescriptor` raises on a closed handle. The handle closes only in deinit, once no `write` can be
    /// running, so this number is never reused under one.
    private let stdinFD: Int32
    private let stdout: ChunkReader
    private let stderr: ChunkReader
    private let tailBox = TailBox()
    private let lock = NSLock()
    private var closed = false

    /// The last 4 KiB of stderr.
    var stderrTail: String { tailBox.text }
    /// stderr's last non-empty line, for `.closed`.
    var stderrLastLine: String { stderrTail.split(whereSeparator: \.isNewline).last.map(String.init) ?? "" }
    /// Unconsumed stdout bytes; stays near `stdoutLimit` however much the server sends.
    var bufferedStdoutBytes: Int { stdout.bufferedBytes }
    static let stdoutLimit = 2 * SFTPFramer.maxPacket

    init(executable: URL, arguments: [String]) throws(SFTPError) {
        let out = Pipe(), err = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = stdin
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch { throw .closed("cannot start \(executable.lastPathComponent)") }
        try? out.fileHandleForWriting.close() // parent's copies, so readers see EOF when the child exits
        try? err.fileHandleForWriting.close()
        // A write to a dead child must fail with EPIPE, not kill the app with SIGPIPE.
        stdinFD = stdin.fileHandleForWriting.fileDescriptor
        _ = fcntl(stdinFD, F_SETNOSIGPIPE, 1)

        stdout = ChunkReader(out.fileHandleForReading, limit: Self.stdoutLimit, backpressure: true)
        stderr = ChunkReader(err.fileHandleForReading, limit: 65536, backpressure: false) { [tailBox] chunk in tailBox.keep(chunk) }
    }

    deinit {
        close()
        try? stdin.fileHandleForWriting.close()
    }

    private var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

    /// On a queue of its own: write(2) blocks while the pipe is full, most of a large upload, and the cooperative pool
    /// has few threads.
    private let writes = DispatchQueue(label: "com.jessestilwell.xpnd.sftp-write")

    func write(_ data: Data) async throws(SFTPError) {
        guard !isClosed else { throw .closed(stderrLastLine) }
        let done = await withCheckedContinuation { finished in
            writes.async { finished.resume(returning: self.writeAll(data)) }
        }
        guard done else { throw .closed(stderrLastLine) }
    }

    private func writeAll(_ data: Data) -> Bool {
        var sent = 0
        while sent < data.count {
            let n = data.withUnsafeBytes { Darwin.write(stdinFD, $0.baseAddress! + sent, data.count - sent) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return false }
            sent += n
        }
        return true
    }

    func read() async throws(SFTPError) -> Data { await stdout.next() }

    func readStderr() async -> Data { await stderr.next() }

    /// Wakes a pending `readStderr()` with empty `Data`, and every later one. `stderrTail` keeps updating.
    func stopReadingStderr() { stderr.stop() }

    /// Waits up to `limit` for stderr to end, so `stderrTail` holds all the process wrote; stdout may end first.
    func stderrEnd(within limit: Duration) async {
        let deadline = ContinuousClock.now + limit
        while !stderr.hasEnded, ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
        }
    }

    /// Its exit status, waiting up to `limit` for the process to end; nil if it's still running then.
    func exitStatus(within limit: Duration) async -> Int32? {
        let deadline = ContinuousClock.now + limit
        while process.isRunning, ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
        }
        return process.isRunning ? nil : process.terminationStatus
    }

    func close() {
        lock.lock()
        let already = closed
        closed = true
        lock.unlock()
        guard !already else { return }
        if process.isRunning { process.terminate() } // its exit fails any write still running with EPIPE
        stdout.stop() // a reader parked at the buffer limit would otherwise wait for room forever
    }
}

actor SFTPClient: RemoteFiles {
    /// Bytes per WRITE: 32 KiB is what every server must accept.
    private static let chunk = 32768
    /// Bytes asked for per READ. A server may send fewer (OpenSSH caps at 255 KiB, 64 KiB before 8.x), and the reply
    /// stays well under `SFTPFramer.maxPacket`; larger would risk one reply outlasting `replyTimeout` on a slow link.
    static let readLength = 131_072
    /// WRITEs and READs in flight at once, 2 MiB and 1 MiB: one round trip carries them all. ssh's own channel window is
    /// 2 MiB, so more would only wait there.
    static let writeWindow = 64, readWindow = 8
    private let transport: any SFTPTransport
    private var framer = SFTPFramer()
    private var queue: [SFTPReply] = []
    private var nextID: UInt32 = 0
    private let replyTimeout: Duration

    /// `replyTimeout`: how long one reply may take before the connection counts as dead (a sleeping Mac's ssh can
    /// sit on a link that's gone, and a FIFO blocks the server in its open).
    init(transport: any SFTPTransport, pending: Data = Data(), replyTimeout: Duration = .seconds(30)) async throws(SFTPError) {
        self.transport = transport
        self.replyTimeout = replyTimeout
        try await transport.write(SFTPRequest.initialize.encoded(id: 0))
        if !pending.isEmpty { queue = try framer.append(pending) }
        guard case .version(3) = try await nextReply() else { throw .protocolError("expected SFTP version 3") }
    }

    private func nextReply() async throws(SFTPError) -> SFTPReply {
        guard queue.isEmpty else { return queue.removeFirst() }
        try await timed { () throws(SFTPError) in
            while queue.isEmpty {
                let data = try await transport.read()
                guard !data.isEmpty else { throw .closed((transport as? SFTPProcess)?.stderrLastLine ?? "") }
                queue = try framer.append(data)
            }
        }
        return queue.removeFirst()
    }

    /// Writes `request` under the next id. On a dead link the pipe to ssh fills and a write waits as a read does.
    private func send(_ request: SFTPRequest) async throws(SFTPError) {
        nextID += 1
        let packet = request.encoded(id: nextID)
        try await timed { () throws(SFTPError) in try await transport.write(packet) }
    }

    /// Runs `work`, and closes the transport if it takes longer than `replyTimeout`: that ends a read or a write that
    /// would otherwise wait forever.
    private func timed(_ work: () async throws(SFTPError) -> Void) async throws(SFTPError) {
        let transport = transport, limit = replyTimeout
        let watchdog = Task { () -> Bool in
            do { try await Task.sleep(for: limit) } catch { return false }
            transport.close()
            return true
        }
        do throws(SFTPError) { try await work() } catch {
            watchdog.cancel()
            if await watchdog.value { throw .closed("The server stopped answering.") }
            throw error
        }
        watchdog.cancel()
    }

    private var busy = false
    private var turns: [CheckedContinuation<Void, Never>] = []

    /// Actor methods interleave at every await, so requests queue here: one in flight, first come first served.
    private func acquire() async {
        if busy { await withCheckedContinuation { turns.append($0) } } else { busy = true }
    }

    private func release() {
        if turns.isEmpty { busy = false } else { turns.removeFirst().resume() } // the turn passes with busy still set
    }

    /// Set once the process ended or its replies stopped making sense: every later request would fail too.
    private(set) var isBroken = false

    private var lastUsed = ContinuousClock.now

    /// Marks the session as just used, so `closeIfIdle` leaves it to whoever was handed it; false once it's broken or
    /// closed. One step, so the sweep can't close it between the check and the mark.
    @discardableResult func touch() -> Bool {
        lastUsed = .now
        return !isBroken
    }

    /// Ends the session once nothing has used it for `limit`. The tab's ssh master waits for every channel it shares
    /// before it exits, so a session left open kept the tab running after `exit`. The next use starts a new one.
    func closeIfIdle(after limit: Duration) -> Bool {
        guard !busy, ContinuousClock.now - lastUsed >= limit else { return false }
        isBroken = true
        transport.close()
        return true
    }

    /// `sent` runs once the request is fully written: a failed write never reached the server.
    private func request(_ request: SFTPRequest, sent: () -> Void = {}) async throws(SFTPError) -> SFTPReply {
        do throws(SFTPError) {
            return try await exchange(request, sent: sent)
        } catch {
            if case .status = error {} else { isBroken = true }
            throw error
        }
    }

    private func exchange(_ request: SFTPRequest, sent: () -> Void) async throws(SFTPError) -> SFTPReply {
        await acquire()
        defer { lastUsed = .now; release() }
        try await send(request)
        sent()
        let reply = try await nextReply()
        guard let id = reply.id else { throw .protocolError("unexpected VERSION") }
        guard id == nextID else { throw .protocolError("reply id \(id), expected \(nextID)") }
        if case .status(_, let code, let message) = reply, code != SFTPStatus.ok, code != SFTPStatus.eof {
            throw .status(code: code, message: message)
        }
        return reply
    }

    /// Sends `batch` in one turn and gives the replies in its order: one round trip for them all. Keep it small enough that
    /// the replies can't fill the stdout buffer while requests are still being written, which would stall the server and
    /// with it the write.
    private func replies(to batch: [SFTPRequest]) async throws(SFTPError) -> [SFTPReply] {
        await acquire()
        defer { lastUsed = .now; release() }
        do throws(SFTPError) {
            let first = nextID + 1
            for request in batch { try await send(request) }
            var byID: [UInt32: SFTPReply] = [:]
            for _ in batch {
                let reply = try await nextReply()
                guard let id = reply.id, (first ... nextID).contains(id), byID[id] == nil else {
                    throw .protocolError("unexpected reply id \(reply.id.map(String.init) ?? "none")")
                }
                byID[id] = reply
            }
            return (first ... nextID).compactMap { byID[$0] }
        } catch {
            isBroken = true
            throw error
        }
    }

    private func expectOK(_ request: SFTPRequest) async throws(SFTPError) {
        guard case .status(_, SFTPStatus.ok, _) = try await self.request(request) else { throw .protocolError("expected STATUS") }
    }

    private func attributes(_ request: SFTPRequest) async throws(SFTPError) -> SFTPAttributes {
        guard case .attrs(_, let attrs) = try await self.request(request) else { throw .protocolError("expected ATTRS") }
        return attrs
    }

    private func handle(_ request: SFTPRequest, sent: () -> Void = {}) async throws(SFTPError) -> Data {
        guard case .handle(_, let h) = try await self.request(request, sent: sent) else { throw .protocolError("expected HANDLE") }
        return h
    }

    /// Runs `body` with an open handle and always closes it; the body's error wins over the close's.
    private func withHandle<T>(_ request: SFTPRequest, sent: () -> Void = {},
                               _ body: (Data) async throws(SFTPError) -> T) async throws(SFTPError) -> T {
        let h = try await handle(request, sent: sent)
        let result: T
        do { result = try await body(h) } catch {
            _ = try? await self.request(.close(h))
            throw error
        }
        try await expectOK(.close(h))
        return result
    }

    func realpath(_ path: String) async throws(SFTPError) -> String {
        guard case .name(_, let entries) = try await request(.realpath(path)), let first = entries.first else {
            throw .protocolError("expected NAME")
        }
        return first.name
    }

    func list(_ path: String) async throws(SFTPError) -> [SFTPEntry] {
        var entries = try await names(in: path)
        let links = entries.indices.filter { entries[$0].attributes.isSymlink }
        let targets = (try? await stats(links.map { path.hasSuffix("/") ? path + entries[$0].name : path + "/" + entries[$0].name })) ?? []
        // A dangling link keeps its own attributes.
        for (i, target) in zip(links, targets) {
            if var target {
                target.viaSymlink = true
                entries[i] = SFTPEntry(name: entries[i].name, attributes: target)
            }
        }
        return entries
    }

    func isEmpty(_ path: String) async throws(SFTPError) -> Bool { try await names(in: path, untilOne: true).isEmpty }

    /// The folder's entries but `.` and `..`, as READDIR gives them. `untilOne` stops after the batch that brings the
    /// first one, so a full folder isn't read to the end.
    private func names(in path: String, untilOne: Bool = false) async throws(SFTPError) -> [SFTPEntry] {
        var entries: [SFTPEntry] = []
        try await withHandle(.opendir(path)) { (h) throws(SFTPError) in
            while !(untilOne && !entries.isEmpty) {
                switch try await self.request(.readdir(h)) {
                case .name(_, let batch): entries += batch.filter { $0.name != "." && $0.name != ".." }
                case .status(_, SFTPStatus.eof, _): return
                default: throw .protocolError("expected NAME")
                }
            }
        }
        return entries
    }

    /// STATs in flight at once.
    static let statWindow = 64

    /// The attributes of each path, nil where the server answered with a status (a dangling link).
    private func stats(_ paths: [String]) async throws(SFTPError) -> [SFTPAttributes?] {
        var results: [SFTPAttributes?] = []
        for start in stride(from: 0, to: paths.count, by: Self.statWindow) {
            for reply in try await replies(to: paths[start ..< min(start + Self.statWindow, paths.count)].map { .stat($0) }) {
                switch reply {
                case .attrs(_, let attributes): results.append(attributes)
                case .status: results.append(nil)
                default: throw .protocolError("expected ATTRS")
                }
            }
        }
        return results
    }

    func stat(_ path: String) async throws(SFTPError) -> SFTPAttributes { try await attributes(.stat(path)) }

    func download(_ path: String, to url: URL) async throws(SFTPError) -> SFTPAttributes {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw .cannotSaveCopy }
        let local = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            return try await withHandle(.open(path, flags: SFTPOpenFlag.read)) { (h) throws(SFTPError) in
                // Before reading: a change made mid-download then counts as a change, and the next save asks.
                let baseline = try await self.attributes(.fstat(h))
                guard baseline.isFile else { throw .status(code: SFTPStatus.failure, message: "only regular files can be opened") }
                var offset: UInt64 = 0, length = Self.readLength
                while true {
                    // As many as the size says are left, and one for the end; a file without one (/proc) goes one by one.
                    let left = (baseline.size ?? 0).subtractingReportingOverflow(offset)
                    let count = left.overflow ? 1 : Int(min(left.partialValue / UInt64(length), UInt64(Self.readWindow - 1))) + 1
                    let batch = try await self.replies(to: (0 ..< count).map {
                        .read(h, offset: offset + UInt64($0 * length), length: UInt32(length))
                    })
                    let pieces = try batch.map { (reply) throws(SFTPError) -> Data? in
                        switch reply {
                        case .data(_, let bytes) where !bytes.isEmpty: return bytes
                        case .status(_, SFTPStatus.eof, _): return nil
                        case .status(_, let code, let message) where code != SFTPStatus.ok: throw .status(code: code, message: message)
                        default: throw .protocolError("expected DATA") // an empty DATA would never advance
                        }
                    }
                    for (i, piece) in pieces.enumerated() {
                        guard let bytes = piece else { return baseline }
                        do { try local.write(contentsOf: bytes) } catch { throw .cannotSaveCopy }
                        offset += UInt64(bytes.count)
                        guard bytes.count < length else { continue }
                        // Short: the reads after it began too far on. With more of the file behind it, that's as much as
                        // this server sends at once, so ask for that.
                        if i + 1 < pieces.count, pieces[i + 1] != nil { length = bytes.count }
                        break
                    }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func overwrite(_ path: String, data: Data) async throws(SFTPError) -> SFTPAttributes {
        var rest = data[...]
        return try await upload(path, flags: SFTPOpenFlag.write | SFTPOpenFlag.truncate) { () throws(SFTPError) -> Data in
            defer { rest = rest.dropFirst(Self.chunk) }
            return Data(rest.prefix(Self.chunk))
        }
    }

    func create(_ path: String, from url: URL) async throws(SFTPError) {
        guard let local = try? FileHandle(forReadingFrom: url) else {
            throw .cannotRead
        }
        defer { try? local.close() }
        _ = try await upload(path, flags: SFTPOpenFlag.write | SFTPOpenFlag.create | SFTPOpenFlag.truncate) { () throws(SFTPError) -> Data in
            do { return try local.read(upToCount: Self.chunk) ?? Data() } catch {
                throw .cannotRead
            }
        }
    }

    /// `next` gives the bytes to write in order; empty `Data` is the end.
    private func upload(_ path: String, flags: UInt32, next: () throws(SFTPError) -> Data) async throws(SFTPError) -> SFTPAttributes {
        var sent = false, opened = false
        do {
            return try await withHandle(.open(path, flags: flags), sent: { sent = true }) { (h) throws(SFTPError) in
                opened = true
                var offset: UInt64 = 0
                while true {
                    var batch: [SFTPRequest] = []
                    while batch.count < Self.writeWindow, case let bytes = try next(), !bytes.isEmpty {
                        batch.append(.write(h, offset: offset, bytes: bytes))
                        offset += UInt64(bytes.count)
                    }
                    if batch.isEmpty { return try await self.attributes(.fstat(h)) }
                    for reply in try await self.replies(to: batch) {
                        guard case .status(_, let code, let message) = reply else { throw .protocolError("expected STATUS") }
                        guard code == SFTPStatus.ok else { throw .status(code: code, message: message) }
                    }
                }
            }
        } catch {
            // An OPEN never sent, or answered with a status, truncated nothing; anything later, or no answer, may have.
            switch error {
            case .status where !opened, .closed where !sent, .incompleteWrite: throw error
            case .status(_, let message), .protocolError(let message), .closed(let message), .local(let message), .sudo(let message):
                throw .incompleteWrite(message)
            }
        }
    }

    func makeFolder(_ path: String) async throws(SFTPError) { try await expectOK(.mkdir(path)) }
    func remove(_ path: String) async throws(SFTPError) { try await expectOK(.remove(path)) }
    func removeFolder(_ path: String) async throws(SFTPError) { try await expectOK(.rmdir(path)) }
    func rename(_ path: String, to new: String) async throws(SFTPError) { try await expectOK(.rename(path, new)) }
    func close() { transport.close() }
}
