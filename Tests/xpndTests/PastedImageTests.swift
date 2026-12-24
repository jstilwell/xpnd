import AppKit
import Testing
@testable import xpnd

@MainActor struct PastedImageTests {
    private func board() -> NSPasteboard { NSPasteboard(name: .init("xpnd-test-\(UUID().uuidString)")) }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "xpnd-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func tiff() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 6, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.tiffRepresentation!
    }

    @Test func keepsPNGAsItIsPrivateToTheUser() throws {
        let pb = board(), dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = NSBitmapImageRep(data: tiff())!.representation(using: .png, properties: [:])!
        pb.clearContents()
        pb.setData(png, forType: .png)
        let url = try #require(PastedImage.save(from: pb, in: dir))
        #expect(try Data(contentsOf: url) == png)
        #expect(url.pathExtension == "png" && ShellQuote.quote(url.lastPathComponent) == url.lastPathComponent)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(PastedImage(url: url).thumbnail?.size == NSSize(width: 8, height: 6))
    }

    @Test func convertsTIFFToPNG() throws {
        let pb = board(), dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        pb.clearContents()
        pb.setData(tiff(), forType: .tiff)
        let url = try #require(PastedImage.save(from: pb, in: dir))
        #expect(try Data(contentsOf: url).prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
    }

    @Test func onlyImagesOverADayOldAreRemoved() throws {
        let dir = try folder(), fm = FileManager.default
        defer { try? fm.removeItem(at: dir) }
        for (name, hours) in [("xpnd-image-0A1B2C3D.png", 25.0), ("xpnd-image-4E5F6071.png", 23), ("mine.png", 99), ("xpnd-image-notes.txt", 99)] {
            let file = dir.appending(path: name)
            try Data([1]).write(to: file)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -hours * 3600)], ofItemAtPath: file.path)
        }
        PastedImage.cleanUp(in: dir, now: Date())
        #expect(try fm.contentsOfDirectory(atPath: dir.path).sorted() == ["mine.png", "xpnd-image-4E5F6071.png", "xpnd-image-notes.txt"])
    }

    @Test func textAloneIsNoImage() throws {
        let pb = board(), dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        pb.clearContents()
        pb.setString("ls", forType: .string)
        #expect(PastedImage.save(from: pb, in: dir) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
}
