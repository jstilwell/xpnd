import Foundation

/// The Files drawer's settings: whether it shows, and which app opens which file. Apps are stored by bundle id,
/// so a moved app still matches. Keys a version didn't have decode to their defaults.
struct FilesSettings: Codable, Equatable, Sendable {
    var enabled = true
    /// Opens the drawer when a tab's login comes up, so it's seen; hiding it lasts until that tab's next login.
    var openOnConnect = true
    /// nil is the Mac's default app for the file.
    var defaultEditor: String?
    /// Lower-cased extension (see `ruleKey(for:)`) to bundle id.
    var rules: [String: String] = [:]

    init(enabled: Bool = true, openOnConnect: Bool = true, defaultEditor: String? = nil, rules: [String: String] = [:]) {
        self.enabled = enabled
        self.openOnConnect = openOnConnect
        self.defaultEditor = defaultEditor
        self.rules = rules
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true,
            openOnConnect: try c.decodeIfPresent(Bool.self, forKey: .openOnConnect) ?? true,
            defaultEditor: try c.decodeIfPresent(String.self, forKey: .defaultEditor),
            rules: try c.decodeIfPresent([String: String].self, forKey: .rules) ?? [:])
    }

    /// The lower-cased extension; "" for none, and for a dotfile like `.bashrc`.
    static func ruleKey(for fileName: String) -> String {
        (fileName as NSString).pathExtension.lowercased()
    }

    /// The rule key for an extension typed in Settings (`conf`, `.YML`), or nil when it isn't one extension.
    static func ruleKey(typed: String) -> String? {
        let ext = typed.trimmingCharacters(in: .whitespaces).drop { $0 == "." }.lowercased()
        guard !ext.isEmpty, ext.allSatisfy({ $0.isLetter || $0.isNumber || "-_+~".contains($0) }) else { return nil }
        return ext
    }

    /// The bundle id to open `fileName` with: its rule, else the default editor; nil means the Mac's default.
    func editor(for fileName: String) -> String? {
        rules[Self.ruleKey(for: fileName)] ?? defaultEditor
    }

    /// The app a downloaded copy opens in: `chosen` (Open With, or `editor(for:)`) when installed, else the default
    /// editor, else the Mac's plain-text app. Never the file type's own default app: for a server's `.command` or
    /// `.terminal` that is Terminal, which would run it.
    func openingApp(chosen: String?, installed: (String) -> URL?, plainText: URL?) -> URL? {
        chosen.flatMap(installed) ?? defaultEditor.flatMap(installed) ?? plainText
    }
}
