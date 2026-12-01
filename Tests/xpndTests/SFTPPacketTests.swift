import Foundation
import Testing
@testable import xpnd

struct SFTPPacketTests {
    private func u32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
    private func str(_ s: String) -> [UInt8] { u32(UInt32(s.utf8.count)) + Array(s.utf8) }
    private func packet(_ body: [UInt8]) -> Data { Data(u32(UInt32(body.count)) + body) }

    private var status: Data { packet([101] + u32(1) + u32(0) + str("ok") + str("")) }
    private var handle: Data { packet([102] + u32(2) + str("h")) }

    @Test func initEncodesVersion3() {
        #expect(SFTPRequest.initialize.encoded(id: 0) == Data([0, 0, 0, 5, 1, 0, 0, 0, 3]))
    }

    @Test func openEncodesPathFlagsAndEmptyAttrs() {
        let encoded = SFTPRequest.open("/a b", flags: SFTPOpenFlag.write | SFTPOpenFlag.truncate).encoded(id: 7)
        let body: [UInt8] = [3] + u32(7) + str("/a b") + u32(0x12) + u32(0)
        #expect(encoded == packet(body))
    }

    @Test func framerSplitsAndJoins() throws {
        let all = status + handle
        var framer = SFTPFramer()
        var replies: [SFTPReply] = []
        let a = all.prefix(5), b = all.dropFirst(5).prefix(all.count - 12), c = all.suffix(7)
        replies += try framer.append(Data(a))
        #expect(replies.isEmpty)
        replies += try framer.append(Data(b))
        #expect(replies == [.status(id: 1, code: 0, message: "ok")])
        replies += try framer.append(Data(c))
        #expect(replies == [.status(id: 1, code: 0, message: "ok"), .handle(id: 2, Data("h".utf8))])
    }

    @Test func framerRefusesOversizedPacket() {
        var framer = SFTPFramer()
        #expect(throws: SFTPError.self) { try framer.append(Data(u32(262_145))) }
    }

    @Test func unknownTypeIsProtocolError() {
        var framer = SFTPFramer()
        #expect(throws: SFTPError.self) { try framer.append(packet([200] + u32(1))) }
    }

    @Test func nameReplyDecodesAttributes() throws {
        var body: [UInt8] = [104] + u32(3) + u32(2)
        body += str("dir") + str("long") + u32(0x1 | 0x4 | 0x8) + [0, 0, 0, 0, 0, 0, 0x10, 0] + u32(0o040755) + u32(5) + u32(1234)
        body += str("link") + str("long") + u32(0x4 | 0x8000_0000) + u32(0o120777) + u32(1) + str("k") + str("v")
        var framer = SFTPFramer()
        let replies = try framer.append(packet(body))
        let dir = SFTPAttributes(size: 4096, permissions: 0o040755, mtime: 1234)
        let link = SFTPAttributes(permissions: 0o120777)
        #expect(replies == [.name(id: 3, [SFTPEntry(name: "dir", attributes: dir), SFTPEntry(name: "link", attributes: link)])])
        #expect(dir.isDirectory && !dir.isSymlink)
        #expect(link.isSymlink && !link.isDirectory)
    }

    @Test func truncatedFieldsThrow() {
        let body: [UInt8] = [104] + u32(3) + u32(5) + str("a") + str("l") + u32(0)
        var framer = SFTPFramer()
        #expect(throws: SFTPError.self) { try framer.append(packet(body)) }
        var huge = SFTPFramer()
        #expect(throws: SFTPError.self) { try huge.append(packet([103] + u32(1) + u32(0xffff_fff0) + [1])) }
    }
}
