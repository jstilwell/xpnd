import AppKit
import ImageIO

/// An image pasted (⌘V) into a terminal: the clipboard's picture saved as a PNG only this user can read, whose path
/// goes in as the paste. Claude Code and other agents take a pasted image path as the image.
struct PastedImage: Identifiable {
    let url: URL
    /// Small, made once: the tab's previews never decode the whole picture again.
    let thumbnail: NSImage?
    var id: URL { url }

    init(url: URL) {
        self.url = url
        thumbnail = Self.thumbnail(of: url)
    }

    /// Saves `pasteboard`'s image in `folder` and returns where; nil when it holds none, or it couldn't be written.
    /// PNG data is kept as it is; anything else AppKit reads as an image (TIFF from Preview, a PDF) is converted.
    static func save(from pasteboard: NSPasteboard, in folder: URL = FileManager.default.temporaryDirectory) -> URL? {
        let png = pasteboard.data(forType: .png) ?? NSImage(pasteboard: pasteboard)?.tiffRepresentation
            .flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }
        guard let png else { return nil }
        // A name with nothing a shell or a server would have to quote, unique enough for a server's shared /tmp.
        let url = folder.appending(path: "xpnd-image-\(UUID().uuidString.prefix(8)).png")
        // Screenshots can be private: 0600 here, and scp gives the server's copy the same mode.
        let saved = FileManager.default.createFile(atPath: url.path, contents: png, attributes: [.posixPermissions: 0o600])
        return saved ? url : nil
    }

    private static func thumbnail(of url: URL) -> NSImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 256] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
}
