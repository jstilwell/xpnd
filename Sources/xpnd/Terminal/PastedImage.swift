import AppKit
import ImageIO

/// An image pasted (⌘V) into a terminal: the clipboard's picture saved as a PNG only this user can read, whose path
/// goes in as the paste. Claude Code and other agents take a pasted image path as the image.
struct PastedImage: Identifiable {
    let url: URL
    /// Big enough for the largest preview on a Retina screen, made once: the previews never decode the whole picture again.
    let thumbnail: NSImage?
    /// Not the path: the same file dropped twice is two previews.
    let id = UUID()

    init(url: URL) {
        self.url = url
        thumbnail = Self.thumbnail(of: url)
    }

    private static let prefix = "xpnd-image-"

    /// Saves `pasteboard`'s image in `folder` and returns where; nil when it holds none, or it couldn't be written.
    /// PNG data is kept as it is; anything else AppKit reads as an image (TIFF from Preview, a PDF) is converted.
    static func save(from pasteboard: NSPasteboard, in folder: URL = FileManager.default.temporaryDirectory) -> URL? {
        let png = pasteboard.data(forType: .png) ?? NSImage(pasteboard: pasteboard)?.tiffRepresentation
            .flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        guard let png else { return nil }
        // A name with nothing a shell would have to quote.
        let url = folder.appending(path: "\(prefix)\(UUID().uuidString.prefix(8)).png")
        // Screenshots can be private.
        let saved = FileManager.default.createFile(atPath: url.path, contents: png, attributes: [.posixPermissions: 0o600])
        return saved ? url : nil
    }

    /// Removes the images saved over a day ago: nothing else does, and screenshots can be private. Not at quit: a program
    /// that outlives the tab (tmux) may still be asked to read one.
    static func cleanUp(in folder: URL = FileManager.default.temporaryDirectory, now: Date) {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where url.lastPathComponent.hasPrefix(prefix) && url.pathExtension == "png" {
            // An unreadable date is kept, never removed.
            if let saved = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               now.timeIntervalSince(saved) > 86400 { try? fm.removeItem(at: url) }
        }
    }

    private static func thumbnail(of url: URL) -> NSImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 768] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
}
