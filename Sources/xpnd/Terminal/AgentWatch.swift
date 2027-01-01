import Foundation

/// A terminal's screen at one moment, as its size and a hash of its text: enough to tell that it changed, and
/// nothing of what it shows is kept.
struct ScreenSnapshot: Equatable, Sendable {
    var columns: Int
    var rows: Int
    var digest: Int
}

/// What an agent's tab is doing, worked out from its screen alone, so it holds for any agent and for one on a
/// server: while the screen keeps changing the agent works, and once it's still, it waits for the user.
struct AgentWatch: Equatable, Sendable {
    enum State: Equatable, Sendable { case working, needsYou, idle }

    /// Changes on this many checks in a row start "working": one redraw (a clock in a status line) doesn't.
    static let sustained = 2
    /// A working agent whose screen has been still this long is waiting.
    static let quiet: Duration = .seconds(4)

    /// A key this recently means the screen's change is its echo.
    static let typingGrace: Duration = .milliseconds(1500)

    private(set) var state = State.idle
    /// When `state` began.
    private(set) var since: ContinuousClock.Instant
    private var last: ScreenSnapshot?
    private var streak = 0
    private var lastChange: ContinuousClock.Instant?

    init(now: ContinuousClock.Instant) { since = now }

    /// One check, about a second after the last. `typing`: keys went into the tab since then, so a change is the
    /// user's own. `seen`: the user is looking at this tab, which answers "needs you" at once.
    /// True when the agent has just begun to need a user who isn't looking.
    mutating func check(_ screen: ScreenSnapshot?, typing: Bool, seen: Bool, now: ContinuousClock.Instant) -> Bool {
        // A resize reflows the text: a new baseline, not a change.
        let comparable = screen != nil && last?.columns == screen?.columns && last?.rows == screen?.rows
        let changed = comparable && last?.digest != screen?.digest && !typing
        last = screen
        if changed {
            streak += 1
            lastChange = now
        } else {
            streak = 0
            // Typing into an agent at work doesn't make it look finished.
            if typing, state == .working { lastChange = now }
        }
        var next = state
        if state == .working {
            if lastChange.map({ now - $0 >= Self.quiet }) ?? true { next = .needsYou }
        } else if streak >= Self.sustained {
            next = .working
        }
        if next == .needsYou, seen { next = .idle }
        guard next != state else { return false }
        state = next
        since = now
        return next == .needsYou
    }

    /// What a tab's agent just did, for Settings → Agents' sounds: began working, or stopped (finished, or asking
    /// the user something: the screen can't tell those apart).
    enum Change: Equatable, Sendable { case started, stopped }

    /// The change between two checks; nil for none, and for an agent that quit or a tab that closed.
    static func change(from old: State?, to new: State?) -> Change? {
        if new == .working, old != .working { return .started }
        if old == .working, new == .needsYou || new == .idle { return .stopped }
        return nil
    }

    // MARK: Which tabs hold an agent

    /// Agents by the name they run under (`GhosttyTerminalHost.programName`). `claude` and `agy` are checked on real
    /// installs; one that shows as `node` or `python` is watched from the tab's menu instead.
    static let programs: Set<String> = ["claude", "agy", "codex", "gemini", "opencode", "aider", "amp", "goose"]

    /// The Mac app whose icon stands for an agent, by bundle id: the user's own copy, so no logo ships with xpnd.
    static let apps = [
        "claude": "com.anthropic.claudefordesktop",
        "agy": "com.google.antigravity",
    ]

    /// The agent in a tab: its program on this Mac, else (`titleCounts`: something runs in the tab that could be
    /// showing a server's agent) the one whose title this is.
    static func agent(program: String?, title: String?, titleCounts: Bool) -> String? {
        if let program, programs.contains(program) { return program }
        return titleCounts && title.flatMap(claudeTopic) != nil ? "claude" : nil
    }

    /// Claude Code titles its terminal with a state glyph, a space and what it's working on: "✳ Fix the login" idle,
    /// "◐ Fix the login" and "◑ …" while busy (captured from 2.1.341, with and without TERM_PROGRAM, so it crosses
    /// SSH). The topic, or nil for any other title.
    static func claudeTopic(_ title: String) -> String? {
        guard let glyph = title.unicodeScalars.first, "✳◐◑".unicodeScalars.contains(glyph),
              let space = title.firstIndex(of: " ") else { return nil }
        return String(title[title.index(after: space)...]).trimmingCharacters(in: .whitespaces)
    }

    /// What the agent says it's working on, for the list: Claude's topic, any other program's own title.
    static func topic(title: String?) -> String? {
        guard let title, !title.isEmpty else { return nil }
        return claudeTopic(title) ?? title
    }

    /// A title as it's kept: one line, no control characters, at most 120 characters; nil for an empty one.
    static func cleanTitle(_ title: String) -> String? {
        let scalars = title.unicodeScalars.filter { $0.properties.generalCategory != .control }
        let text = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : String(text.prefix(120))
    }

    /// "40s", "2m", "3h": how long a state has lasted.
    static func elapsedText(_ duration: Duration) -> String {
        let seconds = max(0, Int(duration.components.seconds))
        return seconds < 60 ? "\(seconds)s" : seconds < 3600 ? "\(seconds / 60)m" : "\(seconds / 3600)h"
    }
}
