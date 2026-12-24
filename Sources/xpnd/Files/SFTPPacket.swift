import Foundation

/// A file's attributes as SFTP v3 reports them. Absent fields stay nil.
struct SFTPAttributes: Equatable, Sendable {
    var size: UInt64?
    var permissions: UInt32?
    var mtime: UInt32?
    /// Set on a symlink entry whose other fields describe its target.
    var viaSymlink = false

    var isDirectory: Bool { permissions.map { $0 & 0o170000 == 0o040000 } ?? false }
    var isSymlink: Bool { viaSymlink || permissions.map { $0 & 0o170000 == 0o120000 } ?? false }
    /// A regular file, or one whose type the server didn't say: a device or FIFO would never end or never open.
    var isFile: Bool { permissions.map { $0 & 0o170000 == 0o100000 } ?? true }
}

struct SFTPEntry: Equatable, Sendable {
    let name: String
    let attributes: SFTPAttributes
}

enum SFTPError: Error, Equatable {
    case status(code: UInt32, message: String)
    case protocolError(String)
    /// The sftp process ended; carries stderr's last line.
    case closed(String)
    /// sudo didn't start the root session, and why: the login itself is up.
    case sudo(String)
    /// A write failed after its OPEN (which truncates) was granted or got no answer: the server file may be partial.
    case incompleteWrite(String)
    /// This Mac's side failed, not the server's: a sentence to show as it is.
    case local(String)

    static let cannotRead = SFTPError.local("Couldn't read that file on this Mac.")
    static let cannotSaveCopy = SFTPError.local("Couldn't save a copy on this Mac.")
}

enum SFTPStatus {
    static let ok: UInt32 = 0
    static let eof: UInt32 = 1
    static let noSuchFile: UInt32 = 2
    static let permissionDenied: UInt32 = 3
    static let failure: UInt32 = 4
}

enum SFTPOpenFlag {
    static let read: UInt32 = 0x1
    static let write: UInt32 = 0x2
    static let create: UInt32 = 0x8
    static let truncate: UInt32 = 0x10
}

enum SFTPRequest {
    case initialize
    case realpath(String)
    case stat(String)
    case opendir(String)
    case readdir(Data)
    case open(String, flags: UInt32)
    case read(Data, offset: UInt64, length: UInt32)
    case write(Data, offset: UInt64, bytes: Data)
    case close(Data)
    case fstat(Data)
    case mkdir(String)
    case remove(String)
    case rmdir(String)
    case rename(String, String)

    /// The length-prefixed packet. INIT carries the version, not an id.
    func encoded(id: UInt32) -> Data {
        var body = Data()
        func int32(_ v: UInt32) { for shift in [24, 16, 8, 0] { body.append(UInt8(truncatingIfNeeded: v >> UInt32(shift))) } }
        func int64(_ v: UInt64) { int32(UInt32(truncatingIfNeeded: v >> 32)); int32(UInt32(truncatingIfNeeded: v)) }
        func string(_ d: Data) { int32(UInt32(truncatingIfNeeded: d.count)); body.append(d) }
        func string(_ s: String) { string(Data(s.utf8)) }
        func head(_ type: UInt8) { body.append(type); int32(id) }

        switch self {
        case .initialize: body.append(1); int32(3)
        case .open(let path, let flags): head(3); string(path); int32(flags); int32(0)
        case .close(let h): head(4); string(h)
        case .read(let h, let offset, let length): head(5); string(h); int64(offset); int32(length)
        case .write(let h, let offset, let bytes): head(6); string(h); int64(offset); string(bytes)
        case .fstat(let h): head(8); string(h)
        case .opendir(let path): head(11); string(path)
        case .readdir(let h): head(12); string(h)
        case .remove(let path): head(13); string(path)
        case .mkdir(let path): head(14); string(path); int32(0)
        case .rmdir(let path): head(15); string(path)
        case .realpath(let path): head(16); string(path)
        case .stat(let path): head(17); string(path)
        case .rename(let old, let new): head(18); string(old); string(new)
        }
        var packet = Data()
        for shift in [24, 16, 8, 0] { packet.append(UInt8(truncatingIfNeeded: UInt32(body.count) >> UInt32(shift))) }
        return packet + body
    }
}

enum SFTPReply: Equatable {
    case version(UInt32)
    case status(id: UInt32, code: UInt32, message: String)
    case handle(id: UInt32, Data)
    case data(id: UInt32, Data)
    case name(id: UInt32, [SFTPEntry])
    case attrs(id: UInt32, SFTPAttributes)

    /// The request it answers; none for VERSION.
    var id: UInt32? {
        switch self {
        case .version: nil
        case .status(let id, _, _), .handle(let id, _), .data(let id, _), .name(let id, _), .attrs(let id, _): id
        }
    }
}

/// Bounds-checked reads over server bytes: every length is checked against what remains before it is used.
private struct ByteReader {
    private let bytes: Data
    private var position = 0

    init(_ bytes: Data) { self.bytes = Data(bytes) }

    var remaining: Int { bytes.count - position }

    private mutating func take(_ count: Int) throws(SFTPError) -> Data {
        guard count >= 0, count <= remaining else { throw .protocolError("truncated") }
        defer { position += count }
        return bytes.subdata(in: position ..< position + count)
    }

    mutating func uint8() throws(SFTPError) -> UInt8 { try take(1)[0] }
    mutating func uint32() throws(SFTPError) -> UInt32 { try take(4).reduce(0) { $0 << 8 | UInt32($1) } }
    mutating func uint64() throws(SFTPError) -> UInt64 { try take(8).reduce(0) { $0 << 8 | UInt64($1) } }

    mutating func string() throws(SFTPError) -> Data {
        let length = try uint32()
        guard UInt64(length) <= UInt64(remaining) else { throw .protocolError("truncated") }
        return try take(Int(length))
    }

    mutating func text() throws(SFTPError) -> String { String(decoding: try string(), as: UTF8.self) }

    mutating func attributes() throws(SFTPError) -> SFTPAttributes {
        let flags = try uint32()
        var attributes = SFTPAttributes()
        if flags & 0x1 != 0 { attributes.size = try uint64() }
        if flags & 0x2 != 0 { _ = try uint32(); _ = try uint32() } // uid, gid: never shown
        if flags & 0x4 != 0 { attributes.permissions = try uint32() }
        if flags & 0x8 != 0 { _ = try uint32(); attributes.mtime = try uint32() }
        if flags & 0x8000_0000 != 0 {
            // Never allocate from the count: each pair is read, and a short packet throws.
            for _ in 0 ..< (try uint32()) { _ = try string(); _ = try string() }
        }
        return attributes
    }
}

/// Splits the sftp process's stdout into replies. Server bytes are untrusted, so a packet over `maxPacket`,
/// an unknown type, or a field that overruns its packet is a protocol error.
struct SFTPFramer {
    static let maxPacket = 262_144
    private var buffer = Data()

    mutating func append(_ bytes: Data) throws(SFTPError) -> [SFTPReply] {
        buffer.append(bytes)
        var replies: [SFTPReply] = []
        while buffer.count >= 4 {
            let length = buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard length >= 1, length <= Self.maxPacket else { throw .protocolError("bad packet length \(length)") }
            guard buffer.count >= 4 + length else { break }
            let body = Data(buffer.subdata(in: buffer.startIndex + 4 ..< buffer.startIndex + 4 + length))
            buffer = Data(buffer.dropFirst(4 + length))
            replies.append(try Self.decode(body))
        }
        return replies
    }

    private static func decode(_ body: Data) throws(SFTPError) -> SFTPReply {
        var reader = ByteReader(body)
        let type = try reader.uint8()
        if type == 2 { return .version(try reader.uint32()) }
        let id = try reader.uint32()
        switch type {
        case 101:
            let code = try reader.uint32()
            let message = reader.remaining > 0 ? try reader.text() : ""
            return .status(id: id, code: code, message: message)
        case 102: return .handle(id: id, try reader.string())
        case 103: return .data(id: id, try reader.string())
        case 104:
            let count = try reader.uint32()
            var entries: [SFTPEntry] = []
            for _ in 0 ..< count {
                let name = try reader.text()
                _ = try reader.string()
                entries.append(SFTPEntry(name: name, attributes: try reader.attributes()))
            }
            return .name(id: id, entries)
        case 105: return .attrs(id: id, try reader.attributes())
        default: throw .protocolError("unknown reply type \(type)")
        }
    }
}
