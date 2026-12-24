import Foundation

/// How the built-in terminal looks and behaves. A plain value type, stored in UserDefaults as JSON; keys a
/// version didn't have decode to their defaults, so an older stored value keeps working.
struct BuiltInTerminalSettings: Codable, Hashable, Sendable {
    enum Scheme: String, Codable, CaseIterable, Sendable { case system, light, dark }
    enum Cursor: String, Codable, CaseIterable, Sendable { case block, bar, underline }
    /// Which Option key types Alt (Meta) instead of special characters; `automatic` is Ghostty's choice for
    /// the keyboard layout (both keys on U.S. layouts, neither elsewhere).
    enum OptionAsAlt: String, Codable, CaseIterable, Sendable { case automatic, both, left, right, off }

    /// nil is JetBrains Mono, which Ghostty has built in.
    var fontName: String?
    var fontSize: Double
    var scheme: Scheme
    var cursor: Cursor
    var cursorBlinks: Bool
    var scrollback: Int
    /// Ghostty theme names (files in its themes folder); nil is plain black on white, or white on black.
    var lightTheme: String? = nil
    var darkTheme: String? = nil
    var ligatures = true
    var fontThicken = false
    /// Line height in percent of the font's own.
    var lineHeight = 100
    /// Space around the text, in points.
    var padding = 4
    var optionAsAlt = OptionAsAlt.automatic
    /// Selecting text copies it. A new key (0.22.0), so the default reached everyone; the old `copyOnSelect` isn't read.
    var copiesSelection = true
    var hideMouseWhileTyping = false
    /// Asks before pasting text with a newline, which a shell would run.
    var pasteProtection = true
    /// Previews of the images pasted into a tab, at the top right of its terminal.
    var showPastedImages = true
    /// Where local shells start; nil (or a folder that's gone) is the home folder.
    var startDirectory: String? = nil
    /// A launch that isn't a login item opens a local shell tab.
    var openAtLaunch = true
    /// A connection gets a new tab; off, one picked while the selected tab is a local shell at its prompt runs there.
    /// A new key (0.19.0), so the default reached everyone; the old `connectInCurrentTab` isn't read.
    var connectsInNewTab = true
    /// Closing a running tab asks first; the prompt's "Don't ask again" turns this off. Quitting always asks.
    var confirmsClose = true

    static let standard = BuiltInTerminalSettings(
        fontName: nil, fontSize: 13, scheme: .system, cursor: .block, cursorBlinks: true, scrollback: 10_000)

    init(fontName: String?, fontSize: Double, scheme: Scheme, cursor: Cursor, cursorBlinks: Bool, scrollback: Int) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.scheme = scheme
        self.cursor = cursor
        self.cursorBlinks = cursorBlinks
        self.scrollback = scrollback
    }

    /// The Appearance pane's settings back to their defaults, and only those.
    func withDefaultLook() -> Self {
        var s = self
        let d = Self.standard
        (s.fontName, s.fontSize, s.ligatures, s.fontThicken, s.lineHeight) = (d.fontName, d.fontSize, d.ligatures, d.fontThicken, d.lineHeight)
        (s.scheme, s.lightTheme, s.darkTheme) = (d.scheme, d.lightTheme, d.darkTheme)
        (s.cursor, s.cursorBlinks, s.padding) = (d.cursor, d.cursorBlinks, d.padding)
        return s
    }

    /// Whether the terminal is dark; `system`: whether the Mac is.
    func isDark(system: Bool) -> Bool {
        switch scheme {
        case .system: system
        case .light: false
        case .dark: true
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let s = Self.standard
        self.init(
            fontName: try c.decodeIfPresent(String.self, forKey: .fontName),
            fontSize: try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? s.fontSize,
            scheme: try c.decodeIfPresent(Scheme.self, forKey: .scheme) ?? s.scheme,
            cursor: try c.decodeIfPresent(Cursor.self, forKey: .cursor) ?? s.cursor,
            cursorBlinks: try c.decodeIfPresent(Bool.self, forKey: .cursorBlinks) ?? s.cursorBlinks,
            scrollback: try c.decodeIfPresent(Int.self, forKey: .scrollback) ?? s.scrollback)
        lightTheme = try c.decodeIfPresent(String.self, forKey: .lightTheme)
        darkTheme = try c.decodeIfPresent(String.self, forKey: .darkTheme)
        ligatures = try c.decodeIfPresent(Bool.self, forKey: .ligatures) ?? s.ligatures
        fontThicken = try c.decodeIfPresent(Bool.self, forKey: .fontThicken) ?? s.fontThicken
        lineHeight = try c.decodeIfPresent(Int.self, forKey: .lineHeight) ?? s.lineHeight
        padding = try c.decodeIfPresent(Int.self, forKey: .padding) ?? s.padding
        optionAsAlt = try c.decodeIfPresent(OptionAsAlt.self, forKey: .optionAsAlt) ?? s.optionAsAlt
        copiesSelection = try c.decodeIfPresent(Bool.self, forKey: .copiesSelection) ?? s.copiesSelection
        hideMouseWhileTyping = try c.decodeIfPresent(Bool.self, forKey: .hideMouseWhileTyping) ?? s.hideMouseWhileTyping
        pasteProtection = try c.decodeIfPresent(Bool.self, forKey: .pasteProtection) ?? s.pasteProtection
        showPastedImages = try c.decodeIfPresent(Bool.self, forKey: .showPastedImages) ?? s.showPastedImages
        startDirectory = try c.decodeIfPresent(String.self, forKey: .startDirectory)
        openAtLaunch = try c.decodeIfPresent(Bool.self, forKey: .openAtLaunch) ?? s.openAtLaunch
        connectsInNewTab = try c.decodeIfPresent(Bool.self, forKey: .connectsInNewTab) ?? s.connectsInNewTab
        confirmsClose = try c.decodeIfPresent(Bool.self, forKey: .confirmsClose) ?? s.confirmsClose
    }
}
