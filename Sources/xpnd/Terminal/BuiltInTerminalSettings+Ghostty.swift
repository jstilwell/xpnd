import Foundation

extension BuiltInTerminalSettings {
    /// The Ghostty config for these settings, as config-file text. `dark` picks the theme; `themes` are the names a
    /// theme may have (the bundled themes folder). A value with a control character is left out, since a newline
    /// would start a line of its own. The fixed lines come last because a later line wins.
    func ghosttyConfig(dark: Bool, themes: Set<String>) -> String {
        var lines: [String] = []
        func set(_ key: String, _ value: String) {
            guard !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return }
            lines.append("\(key) = \(value)")
        }
        if let fontName { set("font-family", fontName) }
        set("font-size", String(fontSize))
        if !ligatures { for feature in ["-calt", "-liga", "-dlig"] { set("font-feature", feature) } }
        set("font-thicken", String(fontThicken))
        set("adjust-cell-height", "\(lineHeight - 100)%")
        let isDark = switch scheme {
        case .system: dark
        case .light: false
        case .dark: true
        }
        if let theme = isDark ? darkTheme : lightTheme, themes.contains(theme) {
            set("theme", theme)
        } else {
            set("background", isDark ? "#000000" : "#ffffff")
            set("foreground", isDark ? "#ffffff" : "#000000")
        }
        set("cursor-style", cursor.rawValue)
        set("cursor-style-blink", String(cursorBlinks))
        set("scrollback-limit-lines", String(scrollback))
        set("copy-on-select", copiesSelection ? "clipboard" : "false")
        set("mouse-hide-while-typing", String(hideMouseWhileTyping))
        set("clipboard-paste-protection", String(pasteProtection))
        switch optionAsAlt {
        case .automatic: break
        case .both: set("macos-option-as-alt", "true")
        case .off: set("macos-option-as-alt", "false")
        case .left, .right: set("macos-option-as-alt", optionAsAlt.rawValue)
        }
        return (lines + Self.fixedGhosttyConfig(padding: padding)).joined(separator: "\n") + "\n"
    }

    /// What xpnd needs whatever the settings say.
    static func fixedGhosttyConfig(padding: Int) -> [String] {
        [
            // The cursor's row is worked out from the padding (`GhosttyTerminalHost.cursorRow`), so it isn't balanced.
            "window-padding-x = \(padding)", "window-padding-y = \(padding)", "window-padding-balance = false",
            // OSC 52 and Kitty clipboard reads would hand a copied password to the remote host.
            "clipboard-read = deny", "clipboard-write = allow",
            // Servers rarely have xterm-ghostty's terminfo.
            "term = xterm-256color", "shell-integration = none",
            "confirm-close-surface = false", "link-previews = false",
            // Only these keys are Ghostty's; xpnd's own shortcuts (⌘W, ⌘T, ⌘⇧]...) stay xpnd's.
            "keybind = clear",
            "keybind = super+c=copy_to_clipboard", "keybind = super+v=paste_from_clipboard",
            "keybind = super+a=select_all", "keybind = super+k=clear_screen",
            "keybind = super+equal=increase_font_size:1", "keybind = super+plus=increase_font_size:1",
            "keybind = super+minus=decrease_font_size:1", "keybind = super+zero=reset_font_size",
            "keybind = super+home=scroll_to_top", "keybind = super+end=scroll_to_bottom",
            "keybind = shift+page_up=scroll_page_up", "keybind = shift+page_down=scroll_page_down",
        ]
    }
}
