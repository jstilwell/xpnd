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
    /// Stays async and non-throwing.
    func close() async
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

    func write(_ data: Data) async throws(SFTPError) {
        guard !isClosed else { throw .closed(stderrLastLine) }
        // shortcut: a blocking write(2) holds a cooperative-pool thread while the pipe is full (the server not reading,
        // at most one per session as requests are serialized); move it to its own thread, or a nonblocking fd with a
        // write source, if many sessions upload at once.
        var sent = 0
        while sent < data.count {
            let n = data.withUnsafeBytes { Darwin.write(stdinFD, $0.baseAddress! + sent, data.count - sent) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw .closed(stderrLastLine) }
            sent += n
        }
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
        let transport = transport, limit = replyTimeout
        // Closing the transport ends a read that would otherwise wait forever.
        let watchdog = Task { () -> Bool in
            do { try await Task.sleep(for: limit) } catch { return false }
            transport.close()
            return true
        }
        do throws(SFTPError) {
            while queue.isEmpty {
                let data = try await transport.read()
                guard !data.isEmpty else { throw .closed((transport as? SFTPProcess)?.stderrLastLine ?? "") }
                queue = try framer.append(data)
            }
        } catch {
            watchdog.cancel()
            if await watchdog.value { throw .closed("The server stopped answering.") }
            throw error
        }
        watchdog.cancel()
        return queue.removeFirst()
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

    /// Marks the session as just used, so `closeIfIdle` leaves it to whoever was handed it.
    func touch() { lastUsed = .now }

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
        nextID += 1
        try await transport.write(request.encoded(id: nextID))
        sent()
        let reply = try await nextReply()
        let id: UInt32
        switch reply {
        case .version: throw .protocolError("unexpected VERSION")
        case .status(let i, _, _), .handle(let i, _), .data(let i, _), .name(let i, _), .attrs(let i, _): id = i
        }
        guard id == nextID else { throw .protocolError("reply id \(id), expected \(nextID)") }
        if case .status(_, let code, let message) = reply, code != SFTPStatus.ok, code != SFTPStatus.eof {
            throw .status(code: code, message: message)
        }
        return reply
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

    /// STATs in flight at once. Bounded so the replies can never fill the stdout buffer while requests are still
    /// being written, which would stall the server and with it the write.
    static let statWindow = 64

    /// The attributes of each path, nil where the server answered with a status (a dangling link). Sent in windows of
    /// `statWindow` in one turn: one round trip per window instead of per path.
    private func stats(_ paths: [String]) async throws(SFTPError) -> [SFTPAttributes?] {
        await acquire()
        defer { lastUsed = .now; release() }
        var results: [SFTPAttributes?] = []
        do throws(SFTPError) {
            for start in stride(from: 0, to: paths.count, by: Self.statWindow) {
                let window = paths[start ..< min(start + Self.statWindow, paths.count)]
                let first = nextID + 1
                for path in window {
                    nextID += 1
                    try await transport.write(SFTPRequest.stat(path).encoded(id: nextID))
                }
                var byID: [UInt32: SFTPAttributes?] = [:]
                for _ in window {
                    let id: UInt32, attributes: SFTPAttributes?
                    switch try await nextReply() {
                    case .attrs(let i, let a): (id, attributes) = (i, a)
                    case .status(let i, _, _): (id, attributes) = (i, nil)
                    default: throw .protocolError("expected ATTRS")
                    }
                    guard (first ... nextID).contains(id), byID[id] == nil else { throw .protocolError("unexpected reply id \(id)") }
                    byID[id] = attributes
                }
                results += (first ... nextID).map { byID[$0] ?? nil }
            }
        } catch {
            isBroken = true
            throw error
        }
        return results
    }

    func stat(_ path: String) async throws(SFTPError) -> SFTPAttributes { try await attributes(.stat(path)) }

    func download(_ path: String, to url: URL) async throws(SFTPError) -> SFTPAttributes {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw .status(code: SFTPStatus.failure, message: "cannot create local file") }
        let local = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            return try await withHandle(.open(path, flags: SFTPOpenFlag.read)) { (h) throws(SFTPError) in
                // Before reading: a change made mid-download then counts as a change, and the next save asks.
                let baseline = try await self.attributes(.fstat(h))
                guard baseline.isFile else { throw .status(code: SFTPStatus.failure, message: "only regular files can be opened") }
                var offset: UInt64 = 0
                while true {
                    switch try await self.request(.read(h, offset: offset, length: UInt32(Self.readLength))) {
                    case .data(_, let bytes) where !bytes.isEmpty:
                        do { try local.write(contentsOf: bytes) } catch {
                            throw .status(code: SFTPStatus.failure, message: "cannot write local file")
                        }
                        offset += UInt64(bytes.count)
                    case .status(_, SFTPStatus.eof, _): return baseline
                    default: throw .protocolError("expected DATA") // an empty DATA would never advance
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
            throw .status(code: SFTPStatus.failure, message: "cannot read local file")
        }
        defer { try? local.close() }
        _ = try await upload(path, flags: SFTPOpenFlag.write | SFTPOpenFlag.create | SFTPOpenFlag.truncate) { () throws(SFTPError) -> Data in
            do { return try local.read(upToCount: Self.chunk) ?? Data() } catch {
                throw .status(code: SFTPStatus.failure, message: "cannot read local file")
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
                while case let bytes = try next(), !bytes.isEmpty {
                    try await self.expectOK(.write(h, offset: offset, bytes: bytes))
                    offset += UInt64(bytes.count)
                }
                return try await self.attributes(.fstat(h))
            }
        } catch {
            // An OPEN never sent, or answered with a status, truncated nothing; anything later, or no answer, may have.
            switch error {
            case .status where !opened, .closed where !sent, .incompleteWrite: throw error
            case .status(_, let message), .protocolError(let message), .closed(let message): throw .incompleteWrite(message)
            }
        }
    }

    func makeFolder(_ path: String) async throws(SFTPError) { try await expectOK(.mkdir(path)) }
    func remove(_ path: String) async throws(SFTPError) { try await expectOK(.remove(path)) }
    func removeFolder(_ path: String) async throws(SFTPError) { try await expectOK(.rmdir(path)) }
    func rename(_ path: String, to new: String) async throws(SFTPError) { try await expectOK(.rename(path, new)) }
    func close() async { transport.close() }
}
