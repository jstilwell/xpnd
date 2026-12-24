import AppKit
import GhosttyKit

/// A raw pointer handed across threads; libghostty's callbacks carry them.
struct GhosttyPointer: @unchecked Sendable { let raw: UnsafeMutableRawPointer }

/// The one libghostty app every built-in tab's surface belongs to, its config, and the callbacks libghostty makes.
/// Adapted from Ghostty's macOS app (Ghostty.App.swift; MIT, see "Ghostty License.txt").
@MainActor final class GhosttyRuntime {
    static let shared = GhosttyRuntime()

    private(set) var app: ghostty_app_t?
    private var config: ghostty_config_t?
    /// What the current config was made from.
    private(set) var settings = AppSettings.shared.builtInTerminal
    private var dark = GhosttyRuntime.systemIsDark
    /// Live surface views by their userdata pointer, so a callback for a view that's gone does nothing.
    private var views: [UnsafeMutableRawPointer: Weak] = [:]
    private struct Weak { weak var view: GhosttySurfaceView? }
    private let secureInput = SecureInput()

    /// The theme names the bundled themes folder offers.
    static let themes: [String] = {
        guard let dir = resourcesDirectory?.appending(path: "themes"),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        return names.filter { !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }()

    static var resourcesDirectory: URL? {
        Bundle.main.resourceURL?.appending(path: "ghostty")
    }

    private init() {
        // Read once by ghostty_init, which also snapshots the environment the surfaces' processes inherit.
        if let dir = Self.resourcesDirectory, FileManager.default.fileExists(atPath: dir.path) {
            setenv("GHOSTTY_RESOURCES_DIR", dir.path, 1)
        }
        // Only argv[0]: Ghostty's command-line actions and config flags aren't xpnd's.
        guard ghostty_init(1, CommandLine.unsafeArgv) == 0 else {
            log.error("libghostty failed to initialize")
            return
        }
        guard let config = Self.makeConfig(settings, dark: dark) else { return }
        self.config = config
        var runtime = Self.runtimeConfig()
        app = ghostty_app_new(&runtime, config)
        guard let app else {
            log.error("libghostty couldn't create its app")
            return
        }
        ghostty_app_set_focus(app, NSApp.isActive)
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let app = GhosttyRuntime.shared.app { ghostty_app_set_focus(app, true) }
                GhosttyRuntime.shared.updateSecureInput()
            }
        }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let app = GhosttyRuntime.shared.app { ghostty_app_set_focus(app, false) }
                GhosttyRuntime.shared.secureInput.update(wanted: false) // it would keep the next app's keys from others
            }
        }
        // A panel of xpnd's own (the launcher, a snippet's form) takes the keyboard without the app deactivating.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { GhosttyRuntime.shared.updateSecureInput() }
            }
        }
        center.addObserver(forName: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if let app = GhosttyRuntime.shared.app { ghostty_app_keyboard_changed(app) } }
        }
    }

    /// The callbacks, made outside the main actor: libghostty calls them from its own threads, and a closure
    /// written in a main-actor function would trap there on Swift's isolation check.
    private nonisolated static func runtimeConfig() -> ghostty_runtime_config_s {
        ghostty_runtime_config_s(
            userdata: nil,
            supports_selection_clipboard: false,
            wakeup_cb: { _ in DispatchQueue.main.async { MainActor.assumeIsolated { GhosttyRuntime.shared.tick() } } },
            action_cb: { _, target, action in GhosttyRuntime.action(target: target, action: action) },
            read_clipboard_cb: { userdata, location, state, mimes, count, list in
                GhosttyRuntime.readClipboard(userdata, location: location, state: state, mimes: mimes, count: count, list: list)
            },
            confirm_read_clipboard_cb: { userdata, confirm, state, request in
                GhosttyRuntime.confirmPaste(userdata, confirm: confirm, state: state, request: request)
            },
            write_clipboard_cb: { userdata, location, content, count, confirm in
                GhosttyRuntime.writeClipboard(userdata, location: location, content: content, count: count, confirm: confirm)
            },
            close_surface_cb: { _, _ in } // a tab closes from xpnd's own tab bar
        )
    }

    static var systemIsDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    func tick() {
        if let app { ghostty_app_tick(app) }
    }

    func register(_ view: GhosttySurfaceView, at pointer: UnsafeMutableRawPointer) { views[pointer] = Weak(view: view) }
    func unregister(_ pointer: UnsafeMutableRawPointer) {
        views[pointer] = nil
        updateSecureInput()
    }
    func view(_ pointer: UnsafeMutableRawPointer?) -> GhosttySurfaceView? { pointer.flatMap { views[$0]?.view } }

    /// On while the tab with the keyboard is at a password prompt.
    func updateSecureInput() {
        secureInput.update(wanted: views.values.contains { $0.view?.wantsSecureInput == true })
    }

    /// New settings, or the system appearance changed: every surface takes the new config.
    func apply(_ settings: BuiltInTerminalSettings) {
        let dark = Self.systemIsDark
        guard settings != self.settings || dark != self.dark else { return } // each tab asks; one update does them all
        // Recorded only once it's made, so a config that couldn't be written is tried again.
        guard let app, let next = Self.makeConfig(settings, dark: dark) else { return }
        self.settings = settings
        self.dark = dark
        let old = config
        config = next
        for surface in views.values.compactMap({ $0.view?.surface }) { setColorScheme(surface) }
        ghostty_app_update_config(app, next)
        if let old { ghostty_config_free(old) }
    }

    /// Which side of the config's theme pair a surface is on, and what a program hears when it asks (CSI ? 996 n) or
    /// follows changes (mode 2031). A surface whose side changes asks for its config again (`reloadConfig`), so `config`
    /// is set before this. Never `ghostty_app_set_color_scheme`: a surface made after it loses its command, and an ssh
    /// tab runs a local shell instead (`GhosttySurfaceTests`).
    func setColorScheme(_ surface: ghostty_surface_t) {
        ghostty_surface_set_color_scheme(surface, settings.isDark(system: dark) ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
    }

    private func reloadConfig(_ surface: ghostty_surface_t) {
        if let config { ghostty_surface_update_config(surface, config) }
    }

    /// A finalized config from the settings, read from a file since libghostty only parses files.
    private static func makeConfig(_ settings: BuiltInTerminalSettings, dark: Bool) -> ghostty_config_t? {
        let folder = FileManager.default.temporaryDirectory
        let file = folder.appending(path: "xpnd-ghostty-\(getpid()).conf"), noTheme = folder.appending(path: "xpnd-no-theme").path
        let text = settings.ghosttyConfig(dark: dark, themes: Set(themes), noTheme: noTheme)
        do {
            // These two stay: every new surface loads its side again. With them gone it keeps the colors all the same.
            for side in ["-light", "-dark"] { try Data().write(to: URL(filePath: noTheme + side)) }
            try text.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            log.error("couldn't write the terminal config: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let config = ghostty_config_new() else { return nil }
        ghostty_config_load_file(config, file.path)
        ghostty_config_finalize(config)
        for i in 0..<ghostty_config_diagnostics_count(config) {
            let message = String(cString: ghostty_config_get_diagnostic(config, i).message)
            log.error("terminal config: \(message, privacy: .public)")
        }
        return config
    }

    // MARK: Callbacks. libghostty may call these off the main thread; each answers at once and does its work on main.

    private nonisolated static func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated(work) } else { DispatchQueue.main.async(execute: work) }
    }

    private nonisolated static func action(target: ghostty_target_s, action: ghostty_action_s) -> Bool {
        guard target.tag == GHOSTTY_TARGET_SURFACE, let surface = target.target.surface,
              let userdata = ghostty_surface_userdata(surface) else { return false }
        let view = GhosttyPointer(raw: userdata)
        switch action.tag {
        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            onMain { GhosttyRuntime.shared.view(view.raw)?.childExited() }
            return true
        case GHOSTTY_ACTION_RELOAD_CONFIG:
            // Answered at once: libghostty reports the new side to the program as soon as this returns.
            guard Thread.isMainThread else { return false }
            let pointer = GhosttyPointer(raw: surface)
            MainActor.assumeIsolated { GhosttyRuntime.shared.reloadConfig(pointer.raw) }
            return true
        case GHOSTTY_ACTION_SECURE_INPUT:
            // libghostty saw the terminal's echo go off for a line of input (sudo, ssh, passwd), or come back.
            let on = action.action.secure_input == GHOSTTY_SECURE_INPUT_ON
            onMain { GhosttyRuntime.shared.view(view.raw)?.readsPassword = on }
            return true
        case GHOSTTY_ACTION_MOUSE_SHAPE:
            let shape = action.action.mouse_shape
            onMain { GhosttyRuntime.shared.view(view.raw)?.setMouseShape(shape) }
            return true
        case GHOSTTY_ACTION_SCROLLBAR:
            let bar = action.action.scrollbar
            let scrollbar = GhosttySurfaceView.Scrollbar(total: bar.total, offset: bar.offset, len: bar.len)
            onMain { GhosttyRuntime.shared.view(view.raw)?.onScrollbar?(scrollbar) }
            return true
        case GHOSTTY_ACTION_MOUSE_VISIBILITY:
            if action.action.mouse_visibility == GHOSTTY_MOUSE_HIDDEN { onMain { NSCursor.setHiddenUntilMouseMoves(true) } }
            return true
        case GHOSTTY_ACTION_OPEN_URL:
            let open = action.action.open_url
            guard let pointer = open.url else { return true }
            let text = String(decoding: UnsafeRawBufferPointer(start: pointer, count: Int(open.len)), as: UTF8.self)
            // A link the remote printed: only web pages open, never a file or another app's URL scheme.
            if let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()) {
                onMain { NSWorkspace.shared.open(url) }
            }
            return true
        case GHOSTTY_ACTION_RING_BELL:
            onMain { NSSound.beep() }
            return true
        case GHOSTTY_ACTION_SET_TITLE:
            // The program's own title: an agent's says what it's on (`AgentWatch`). Shown, never logged.
            let title = action.action.set_title.title.flatMap { AgentWatch.cleanTitle(String(cString: $0)) }
            onMain { GhosttyRuntime.shared.view(view.raw)?.title = title }
            return true
        case GHOSTTY_ACTION_RENDER, GHOSTTY_ACTION_PWD, GHOSTTY_ACTION_CELL_SIZE,
             GHOSTTY_ACTION_COLOR_CHANGE, GHOSTTY_ACTION_RENDERER_HEALTH, GHOSTTY_ACTION_CONFIG_CHANGE:
            return true
        default:
            return false // tabs, splits, windows and the rest belong to Ghostty's own app
        }
    }

    /// A paste (⌘V). OSC 52 and Kitty reads never get here: `clipboard-read = deny` refuses them inside libghostty.
    private nonisolated static func readClipboard(
        _ userdata: UnsafeMutableRawPointer?, location: ghostty_clipboard_e, state: UnsafeMutableRawPointer?,
        mimes: UnsafePointer<UnsafePointer<CChar>?>?, count: Int, list: Bool
    ) -> ghostty_clipboard_read_result_e {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, let userdata else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        let wanted = (0..<count).compactMap { mimes?[$0].map { String(cString: $0) } }
        guard list || wanted.contains("text/plain") else { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
        let view = GhosttyPointer(raw: userdata)
        let pending = state.map { GhosttyPointer(raw: $0) }
        onMain {
            guard let host = GhosttyRuntime.shared.view(view.raw), let surface = host.surface else { return }
            let text = NSPasteboard.general.string(forType: .string)
            // Text wins (cells copied from a spreadsheet carry a picture too); an image alone goes in as a file's path.
            if text == nil, !list, wanted.contains("text/plain"), host.onPasteImage?(.general) == true {
                complete(surface, text: nil, listing: false, state: pending?.raw)
                return
            }
            complete(surface, text: wanted.contains("text/plain") ? text : nil, listing: list && text != nil,
                     state: pending?.raw)
        }
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    /// Paste protection: text with a newline asks first, since a shell would run each line.
    private nonisolated static func confirmPaste(
        _ userdata: UnsafeMutableRawPointer?, confirm: UnsafePointer<ghostty_clipboard_confirm_s>?,
        state: UnsafeMutableRawPointer?, request: ghostty_clipboard_request_e
    ) {
        guard let userdata else { return }
        var text: String?
        if request == GHOSTTY_CLIPBOARD_REQUEST_PASTE, let c = confirm?.pointee, let contents = c.contents {
            for i in 0..<c.contents_len where String(cString: contents[i].mime) == "text/plain" {
                text = String(decoding: UnsafeRawBufferPointer(start: contents[i].data, count: contents[i].len), as: UTF8.self)
            }
        }
        let view = GhosttyPointer(raw: userdata)
        let pending = state.map { GhosttyPointer(raw: $0) }
        onMain {
            guard let host = GhosttyRuntime.shared.view(view.raw), let surface = host.surface else { return }
            guard let text, let window = host.window else {
                ghostty_surface_deny_clipboard_request(surface, pending?.raw)
                return
            }
            let alert = NSAlert()
            alert.messageText = "Paste text with more than one line?"
            alert.informativeText = "A shell runs each line as a command. "
                + "\(text.split(whereSeparator: \.isNewline).count) lines, \(text.count) characters."
            alert.addButton(withTitle: "Paste")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated {
                    guard let surface = GhosttyRuntime.shared.view(view.raw)?.surface else { return }
                    if response == .alertFirstButtonReturn {
                        complete(surface, text: text, listing: false, state: pending?.raw, confirmed: true)
                    } else {
                        ghostty_surface_deny_clipboard_request(surface, pending?.raw)
                    }
                }
            }
        }
    }

    private static func complete(_ surface: ghostty_surface_t, text: String?, listing: Bool,
                                 state: UnsafeMutableRawPointer?, confirmed: Bool = false) {
        let mime = strdup("text/plain")
        defer { free(mime) }
        let bytes = Array((text ?? "").utf8CString)
        bytes.withUnsafeBufferPointer { buffer in
            var content = ghostty_clipboard_content_s(mime: mime, data: buffer.baseAddress, len: buffer.count - 1)
            var available: [UnsafePointer<CChar>?] = listing ? [UnsafePointer(mime)] : []
            withUnsafePointer(to: &content) { contentPointer in
                available.withUnsafeMutableBufferPointer { availableBuffer in
                    var complete = ghostty_clipboard_complete_s(
                        contents: text == nil ? nil : contentPointer, contents_len: text == nil ? 0 : 1,
                        available: availableBuffer.baseAddress, available_len: availableBuffer.count,
                        confirmed: confirmed, remember: false)
                    ghostty_surface_complete_clipboard_request(surface, &complete, state)
                }
            }
        }
    }

    /// Copy (⌘C or a selection), and OSC 52 writes from the remote (`clipboard-write = allow`, as before), which is how
    /// tmux, vim and others that take the mouse copy what's selected in them. Text only.
    private nonisolated static func writeClipboard(
        _ userdata: UnsafeMutableRawPointer?, location: ghostty_clipboard_e,
        content: UnsafePointer<ghostty_clipboard_content_s>?, count: Int, confirm: Bool
    ) {
        guard location == GHOSTTY_CLIPBOARD_STANDARD, !confirm, let content else { return }
        var text: String?
        for i in 0..<count where String(cString: content[i].mime) == "text/plain" {
            text = String(decoding: UnsafeRawBufferPointer(start: content[i].data, count: content[i].len), as: UTF8.self)
        }
        guard let text else { return }
        // Selected blank cells (a copy comes with HTML too) mustn't empty the clipboard; a program's empty write may.
        if text.isEmpty, count > 1 { return }
        let view = userdata.map { GhosttyPointer(raw: $0) }
        onMain {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            if !text.isEmpty { GhosttyRuntime.shared.view(view?.raw)?.onCopy?(text.count) }
        }
    }
}
