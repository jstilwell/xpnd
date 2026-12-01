import Foundation

/// A Ghostty theme's colours, read from its file for Settings' previews (libghostty reads the file itself).
struct GhosttyTheme: Equatable, Sendable {
    /// 0xRRGGBB.
    var background: UInt32
    var foreground: UInt32
    var cursor: UInt32?
    /// The 16 ANSI colours.
    var palette: [UInt32]

    /// Plain black on white, or white on black: what a nil theme is.
    static func plain(dark: Bool) -> GhosttyTheme {
        GhosttyTheme(background: dark ? 0x000000 : 0xFFFFFF, foreground: dark ? 0xFFFFFF : 0x000000, cursor: nil,
                     palette: dark ? darkPalette : lightPalette)
    }

    private static let darkPalette: [UInt32] = [
        0x1D1F21, 0xCC6666, 0xB5BD68, 0xF0C674, 0x81A2BE, 0xB294BB, 0x8ABEB7, 0xC5C8C6,
        0x666666, 0xD54E53, 0xB9CA4A, 0xE7C547, 0x7AA6DA, 0xC397D8, 0x70C0B1, 0xEAEAEA,
    ]
    private static let lightPalette: [UInt32] = [
        0x000000, 0xC91B00, 0x00A600, 0xA68B00, 0x0225C7, 0xC930C7, 0x00A6B2, 0xBFBFBF,
        0x686868, 0xFF6E67, 0x5FBA3E, 0xC2A800, 0x6871FF, 0xFF77FF, 0x2CB8C4, 0xFFFFFF,
    ]

    var isDark: Bool {
        let r = Double((background >> 16) & 0xFF), g = Double((background >> 8) & 0xFF), b = Double(background & 0xFF)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b < 128
    }

    /// nil when the text has no background or foreground. Missing palette entries keep the plain palette's.
    init?(parsing text: String) {
        var background: UInt32?, foreground: UInt32?, cursor: UInt32?
        var palette = Self.darkPalette
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "background": background = Self.hex(parts[1])
            case "foreground": foreground = Self.hex(parts[1])
            case "cursor-color": cursor = Self.hex(parts[1])
            case "palette":
                let entry = parts[1].split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if entry.count == 2, let index = Int(entry[0]), (0..<16).contains(index), let color = Self.hex(entry[1]) {
                    palette[index] = color
                }
            default: continue
            }
        }
        guard let background, let foreground else { return nil }
        self.init(background: background, foreground: foreground, cursor: cursor, palette: palette)
    }

    init(background: UInt32, foreground: UInt32, cursor: UInt32?, palette: [UInt32]) {
        self.background = background
        self.foreground = foreground
        self.cursor = cursor
        self.palette = palette
    }

    private static func hex(_ text: String) -> UInt32? {
        let digits = text.hasPrefix("#") ? text.dropFirst() : Substring(text)
        guard digits.count == 6 else { return nil }
        return UInt32(digits, radix: 16)
    }

    /// The bundled theme `name`, read once.
    @MainActor static func named(_ name: String) -> GhosttyTheme? {
        if let cached = cache[name] { return cached }
        guard let dir = GhosttyRuntime.resourcesDirectory?.appending(path: "themes"),
              !name.contains("/"),
              let text = try? String(contentsOf: dir.appending(path: name), encoding: .utf8) else { return nil }
        let theme = GhosttyTheme(parsing: text)
        cache[name] = theme
        return theme
    }

    /// Reads every bundled theme into the cache off the main actor: all 819 files took 30-90 ms, which the
    /// theme browser's light/dark filter would otherwise spend on the main thread as it opens.
    @MainActor static func loadAll() async {
        guard let dir = GhosttyRuntime.resourcesDirectory?.appending(path: "themes") else { return }
        let names = GhosttyRuntime.themes.filter { cache[$0] == nil }
        let read = await Task.detached {
            names.map { name in
                (name, (try? String(contentsOf: dir.appending(path: name), encoding: .utf8)).flatMap(GhosttyTheme.init(parsing:)))
            }
        }.value
        for (name, theme) in read { cache[name] = theme }
    }

    @MainActor private static var cache: [String: GhosttyTheme?] = [:]
}
