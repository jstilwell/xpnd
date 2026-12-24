import AppKit
import Carbon.HIToolbox
import Testing
@testable import xpnd

/// A real libghostty surface running a small script, for what only the library can answer.
@MainActor struct GhosttySurfaceTests {
    @MainActor private struct Running {
        let view: GhosttySurfaceView
        let window: NSWindow
        let output: URL
        var text: String { (try? String(contentsOf: output, encoding: .utf8)) ?? "" }

        /// The parallel suite can hold the main actor for seconds, so the bound is far off.
        func waits(for done: @MainActor (String) -> Bool) async throws {
            for _ in 0 ..< 200 where !done(text) { try await Task.sleep(for: .milliseconds(50)) }
        }
    }

    /// Runs `script` in raw mode, everything the terminal sends it going to `output` as `cat -v` shows it.
    private func run(_ script: String) throws -> Running {
        _ = NSApplication.shared
        let output = FileManager.default.temporaryDirectory.appending(path: "xpnd-surface-\(UUID())")
        let command = "/bin/sh -c 'stty raw -echo; \(script); cat -uv > \(output.path)'"
        let view = try #require(GhosttySurfaceView(runtime: .shared, command: command, environment: [:]))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.makeFirstResponder(view)
        return Running(view: view, window: window, output: output)
    }

    private func key(_ code: Int, _ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1, windowNumber: 0,
                                      context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                      isARepeat: false, keyCode: UInt16(code)))
    }

    /// vim, bat and the like ask the terminal whether it's dark (CSI ? 996 n) and pick their colors by the answer.
    @Test func aProgramIsToldTheSchemeInUse() async throws {
        let t = try run(#"printf "\033[?996n""#)
        defer { t.view.close(); try? FileManager.default.removeItem(at: t.output) }
        let dark = AppSettings.shared.builtInTerminal.isDark(system: GhosttyRuntime.systemIsDark)
        try await t.waits { $0.contains("n") }
        #expect(t.text == (dark ? "^[[?997;1n" : "^[[?997;2n"))
    }

    /// The one line of the config that matters most: a remote program asking for the clipboard gets nothing. The status
    /// report asked for after it shows the terminal read that far.
    @Test func aProgramCantReadTheClipboard() async throws {
        let t = try run(#"printf "\033]52;c;?\007\033[5n""#)
        defer { t.view.close(); try? FileManager.default.removeItem(at: t.output) }
        try await t.waits { $0.contains("n") }
        #expect(t.text == "^[[0n")
    }

    /// As in Terminal, iTerm2 and Ghostty: ⌘← ⌘→ to the ends of the line, ⌥← ⌥→ by word, ⌘⌫ clears it.
    @Test func macEditingKeysReachTheShell() async throws {
        let t = try run("printf ready")
        defer { t.view.close(); try? FileManager.default.removeItem(at: t.output) }
        try await t.waits { _ in FileManager.default.fileExists(atPath: t.output.path) }
        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!), right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        let arrow: NSEvent.ModifierFlags = [.numericPad, .function]
        for event in [try key(kVK_LeftArrow, left, arrow.union(.command)), try key(kVK_RightArrow, right, arrow.union(.command)),
                      try key(kVK_Delete, "\u{7F}", .command)] {
            #expect(t.view.performKeyEquivalent(with: event))
        }
        t.view.keyDown(with: try key(kVK_LeftArrow, left, arrow.union(.option)))
        t.view.keyDown(with: try key(kVK_RightArrow, right, arrow.union(.option)))
        try await t.waits { $0.contains("^[f") }
        #expect(t.text == "^A^E^U^[b^[f")
    }

    /// libghostty's own right-click selects the word under it and, with copy on select, replaces the clipboard.
    @Test func aRightClickOffersTheMenuAndSelectsNothing() async throws {
        let t = try run("printf words")
        defer { t.view.close(); try? FileManager.default.removeItem(at: t.output) }
        try await t.waits { _ in FileManager.default.fileExists(atPath: t.output.path) }
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: 12, y: 390), modifierFlags: [], timestamp: 1, windowNumber: t.window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let menu = try #require(t.view.menu(for: click))
        #expect(menu.items.map(\.title) == ["Copy", "Paste", "Select All"])
        // Nothing is selected, so there is nothing to copy. (Selecting here would copy to the real clipboard.)
        #expect(!t.view.validateMenuItem(try #require(menu.items.first)))
    }
}
