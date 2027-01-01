import Foundation

/// When a shell tab reads its folder's past sessions, and when their panel shows and hides by itself.
enum PastSessionsRule {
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
            // A folder it wasn't in a moment ago, including back at its prompt after a program: read it again.
            if old != folder {
                session.pastSessionsFolder = folder
                session.pastSessionsShown = false
                session.pastSessionsLoad?.cancel()
                session.pastSessionsLoad = nil
                if let folder {
                    loadPastSessions(session, folder: folder) { count in
                        PastSessionsRule.opens(mode: mode, oldFolder: old, newFolder: folder, count: count,
                                               isSelected: session.id == self.selected)
                    }
                } else {
                    session.pastSessions = []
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

    /// Types `<agent> --resume <id>` (or `--continue` for nil, the newest listed for that agent) into the tab's shell
    /// at its prompt; false if it's busy, or if that session has opened in another tab since the list was read: two
    /// copies of one session write the same file.
    @discardableResult
    func resume(_ id: UUID?, agent: PastSessionAgent = .claude, in session: TerminalSession) -> Bool {
        if let target = id ?? session.pastSessions.first(where: { $0.agent == agent })?.id,
           isPastSessionOpen(target, agent: agent) {
            if let folder = session.pastSessionsFolder { loadPastSessions(session, folder: folder) { _ in false } }
            return false
        }
        guard session.host.run(agent.command(resuming: id), installsSocket: false) else { return false }
        session.pastSessionsShown = false
        return true
    }

    /// Moves a session to the Trash and reads the folder again. A session that's open is never trashed.
    func trashPastSession(_ id: UUID, in session: TerminalSession) {
        guard let folder = session.pastSessionsFolder,
              let past = session.pastSessions.first(where: { $0.id == id && !$0.isOpen }) else { return }
        trash([past.id], agent: past.agent, folder: folder)
        loadPastSessions(session, folder: folder) { _ in false }
    }

    /// Moves the listed sessions that aren't open to the Trash (for `agent`, or all agents if nil): the ones Clear
    /// All's question counted, so the folder isn't read again on the main thread, and one that opened since is still
    /// spared.
    func trashAllPastSessions(for agent: PastSessionAgent? = nil, in session: TerminalSession) {
        guard let folder = session.pastSessionsFolder else { return }
        let closed = session.pastSessions.filter { !$0.isOpen && (agent == nil || $0.agent == agent) }
        for kind in PastSessionAgent.allCases {
            let ids = closed.filter { $0.agent == kind }.map(\.id)
            if !ids.isEmpty { trash(ids, agent: kind, folder: folder) }
        }
        loadPastSessions(session, folder: folder) { _ in false }
    }

    private func isPastSessionOpen(_ id: UUID, agent: PastSessionAgent) -> Bool {
        switch agent {
        case .claude: ClaudeSessions.openIDs(root: claudeRoot, isAlive: ClaudeSessions.isAlive).contains(id)
        case .agy: isAntigravityOpen(antigravityRoot, id)
        }
    }

    private func trash(_ ids: [UUID], agent: PastSessionAgent, folder: String) {
        switch agent {
        case .claude:
            try? ClaudeSessions.trash(ids, folder: folder, root: claudeRoot, isAlive: ClaudeSessions.isAlive, using: trashItem)
        case .agy:
            try? AntigravitySessions.trash(ids, root: antigravityRoot, isOpen: isAntigravityOpen, using: trashItem)
        }
    }

    /// Reads `folder`'s sessions off the main thread, keeps them if the tab is still there, and opens the panel when
    /// `opens` says so for the count read.
    private func loadPastSessions(_ session: TerminalSession, folder: String, opens: @escaping @MainActor (Int) -> Bool) {
        session.pastSessionsLoad?.cancel()
        let claude = claudeRoot
        let antigravity = antigravityRoot
        let agyOpen = isAntigravityOpen
        session.pastSessionsLoad = Task { [weak self, weak session] in
            let list = await Task.detached {
                let all = ClaudeSessions.list(folder: folder, root: claude, isAlive: ClaudeSessions.isAlive)
                    + AntigravitySessions.list(folder: folder, root: antigravity, isOpen: agyOpen)
                return all.sorted { $0.modified > $1.modified }
            }.value
            guard self != nil, let session, !Task.isCancelled, session.pastSessionsFolder == folder else { return }
            session.pastSessions = list
            if opens(list.count) {
                session.pastSessionsShown = true
                session.pastSessionsShownAt = .now
            }
        }
    }
}
