import AppKit

/// The sound played after a snippet expands (Settings → Text Expansion).
enum ExpansionSound: Codable, Hashable, Sendable {
    case none
    /// A sound in /System/Library/Sounds, by name ("Pop").
    case system(String)
    /// An audio file the user chose, by absolute path. It stays where it is; gone, it plays nothing.
    case file(String)

    /// The Mac's alert sounds, read from disk so a macOS that adds or drops one is followed.
    static let systemNames: [String] = {
        let folder = URL(fileURLWithPath: "/System/Library/Sounds")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "aiff" }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }()

    /// A fresh sound to play, or nil for none, an unknown name, or a file that's missing or isn't audio.
    @MainActor var sound: NSSound? {
        switch self {
        case .none: nil
        case .system(let name): NSSound(named: name)
        case .file(let path): NSSound(contentsOf: URL(fileURLWithPath: path), byReference: true)
        }
    }
}
