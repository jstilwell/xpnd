import Foundation

/// When a shell tab reads its folder's past sessions, and when their panel shows and hides by itself.
enum PastSessionsRule {
    /// Read again: the tab is in a folder it wasn't in a moment ago, including back at its prompt after a program.
    static func reloads(oldFolder: String?, newFolder: String?) -> Bool {
        newFolder != nil && oldFolder != newFolder
    }

    /// Slide in by itself: Open by itself, a change from one folder to another (not a tab's first, nor the prompt
    /// coming back after a program), sessions there, and the tab is the one shown.
    static func opens(mode: PastSessionsMode, oldFolder: String?, newFolder: String?, count: Int, isSelected: Bool) -> Bool {
        mode == .automatic && oldFolder != nil && newFolder != nil && oldFolder != newFolder && count > 0 && isSelected
    }

    /// Slide away: a key or a click in the terminal since it showed. Mouse-over mode goes with the pointer instead.
    static func hides(mode: PastSessionsMode, shownAt: ContinuousClock.Instant?, lastKey: ContinuousClock.Instant?,
                      lastClick: ContinuousClock.Instant?) -> Bool {
        guard mode == .automatic || mode == .button, let shownAt else { return false }
        return [lastKey, lastClick].contains { $0.map { $0 > shownAt } ?? false }
    }
}

extension TerminalSessions {
    /// Each second, after `follow`: every local shell at its prompt gets its folder's sessions, read off the main
    /// thread when the folder changes; the selected one's panel opens or hides as `PastSessionsRule` says.
    // shortcut: polled, so the panel lags a cd or a key by up to a second; upgrade if libghostty reports OSC 7 and keys
    func followPastSessions(mode: PastSessionsMode) {
        for session in sessions where session.kind == .terminal {
            let eligible = mode != .off && session.isLive && session.connectionID == nil && session.program == nil
            let folder = eligible ? session.host.workingDirectory : nil
            let old = session.pastSessionsFolder
            if old != folder {
                session.pastSessionsFolder = folder
                session.pastSessionsShown = false
                session.pastSessionsLoad?.cancel()
                session.pastSessionsLoad = nil
                if folder == nil { session.pastSessions = [] }
            }
            if let folder, PastSessionsRule.reloads(oldFolder: old, newFolder: folder) {
                loadPastSessions(session, folder: folder) { count in
                    PastSessionsRule.opens(mode: mode, oldFolder: old, newFolder: folder, count: count,
                                           isSelected: session.id == self.selected)
                }
            }
            if session.pastSessionsShown, PastSessionsRule.hides(mode: mode, shownAt: session.pastSessionsShownAt,
                                                                 lastKey: session.host.lastInput, lastClick: session.host.lastClick) {
                session.pastSessionsShown = false
            }
        }
    }

    /// Shows or hides the selected tab's panel (its button, the pointer), noting when, so a later key hides it again.
    /// Showing reads the folder again, so a session opened since then shows as Open before it can be picked.
    func showPastSessions(_ shown: Bool, in session: TerminalSession) {
        session.pastSessionsShown = shown
        guard shown else { return }
        session.pastSessionsShownAt = .now
        if let folder = session.pastSessionsFolder { loadPastSessions(session, folder: folder) { _ in false } }
    }

    /// Types `claude --resume <id>` (or `--continue` for nil) into the tab's shell at its prompt; false if it's busy.
    @discardableResult
    func resume(_ id: UUID?, in session: TerminalSession) -> Bool {
        guard session.host.run(ClaudeSessions.command(resuming: id), installsSocket: false) else { return false }
        session.pastSessionsShown = false
        return true
    }

    /// Moves a session to the Trash and reads the folder again. A session that's open is never trashed.
    func trashPastSession(_ id: UUID, in session: TerminalSession) {
        guard let folder = session.pastSessionsFolder,
              session.pastSessions.contains(where: { $0.id == id && !$0.isOpen }) else { return }
        try? ClaudeSessions.trash(id, folder: folder, root: claudeRoot, isAlive: ClaudeSessions.isAlive, using: trashItem)
        loadPastSessions(session, folder: folder) { _ in false }
    }

    /// Moves every session of the tab's folder that isn't open to the Trash; returns how many.
    @discardableResult
    func trashAllPastSessions(in session: TerminalSession) -> Int {
        guard let folder = session.pastSessionsFolder else { return 0 }
        let count = (try? ClaudeSessions.trashAll(folder: folder, root: claudeRoot, isAlive: ClaudeSessions.isAlive,
                                                  using: trashItem)) ?? 0
        loadPastSessions(session, folder: folder) { _ in false }
        return count
    }

    /// Reads `folder`'s sessions off the main thread, keeps them if the tab is still there, and opens the panel when
    /// `opens` says so for the count read.
    private func loadPastSessions(_ session: TerminalSession, folder: String, opens: @escaping @MainActor (Int) -> Bool) {
        session.pastSessionsLoad?.cancel()
        let root = claudeRoot
        session.pastSessionsLoad = Task { [weak self, weak session] in
            let list = await Task.detached { ClaudeSessions.list(folder: folder, root: root, isAlive: ClaudeSessions.isAlive) }.value
            guard let self, let session, !Task.isCancelled, session.pastSessionsFolder == folder else { return }
            session.pastSessions = list
            if opens(list.count) {
                session.pastSessionsShown = true
                session.pastSessionsShownAt = .now
            }
        }
    }
}
