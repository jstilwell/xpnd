import AppKit
import os
import SQLite3
import Testing
@testable import xpnd

@MainActor private final class FakeHost: TerminalHost {
    let view = NSView()
    var onExit: ((Int32?) -> Void)?
    var onDisconnect: ((String?) -> Void)?
    var onReconnecting: (() -> Void)?
    var terminated = false
    var reconnects = 0
    func terminate() { terminated = true }
    func apply(_ settings: BuiltInTerminalSettings) {}
    var onReconnect: () -> Void = {}
    func reconnect() {
        reconnects += 1
        onReconnect()
    }
    var commandUsed = 0
    func noteCommandUsed() { commandUsed += 1 }
    func exit(_ status: Int32?) { onExit?(status) }
    func disconnect(_ reason: String?) { onDisconnect?(reason) }
    var needsCloseConfirmation = true
    var uploadSocket: String?
    var runningProgram: String?
    var workingDirectory: String?
    var terminalTitle: String?
    var screen: ScreenSnapshot?
    func screenSnapshot() -> ScreenSnapshot? { screen }
    var lastInput: ContinuousClock.Instant?
    /// A screen that differs from the last one, as an agent at work shows.
    func redraw() { screen = ScreenSnapshot(columns: 80, rows: 24, digest: (screen?.digest ?? 0) + 1) }
    /// A local shell at its prompt takes a typed line.
    var takesLines = false
    var lines: [String] = []
    /// Whether each typed line installed a connection's socket, in order.
    var installedSockets: [Bool] = []
    func run(_ line: String, installsSocket: Bool) -> Bool {
        guard takesLines else { return false }
        lines.append(line)
        installedSockets.append(installsSocket)
        return true
    }
    var lastClick: ContinuousClock.Instant?
    /// Whether a password prompt is at the cursor.
    var atPrompt = false
    /// The host the prompt names, if any.
    var promptFor: String?
    var sent: [String] = []
    func sendPassword(_ password: String, onlyFor host: String?) -> Bool {
        guard atPrompt, host == nil || host == promptFor else { return false }
        atPrompt = false
        sent.append(password)
        return true
    }
}

@MainActor private final class HostLog {
    var all: [FakeHost] = []
    var requests: [TabRequest] = []
}

@MainActor @Suite struct TerminalSessionsTests {
    private let hosts = HostLog()
    let sessions: TerminalSessions

    init() {
        let log = hosts
        sessions = TerminalSessions { request in
            let host = FakeHost()
            log.requests.append(request)
            log.all.append(host)
            return host
        }
        // Keep unit tests isolated from the host Mac's real ~/.gemini/antigravity-cli.
        sessions.antigravityRoot = FileManager.default.temporaryDirectory.appending(path: "no-agy-\(UUID().uuidString)")
    }

    @discardableResult private func open(_ name: String) -> TerminalSession.ID {
        sessions.open(.terminal(SSHCommand(arguments: ["ssh", name])), for: Connection(name: name, host: name), color: .blue)
    }

    @discardableResult private func openDesktop(_ name: String) -> TerminalSession.ID {
        let config = RDPOptions().resolved(over: .standard, host: name, port: 3389, username: nil, domain: nil)
        return sessions.open(.remoteDesktop(config, password: "", gatewayPassword: nil),
                             for: Connection(name: name, type: .rdp, host: name), color: nil)
    }

    @Test func aConnectionRunsInTheSelectedIdleShell() {
        let shell = sessions.openLocal(URL(filePath: "/tmp"))
        hosts.all[0].takesLines = true
        #expect(sessions.runInSelectedShell(SSHCommand(arguments: ["ssh", "web"]), for: Connection(name: "web", host: "web").id) == shell)
        #expect(hosts.all[0].lines == ["ssh web"])
        hosts.all[0].takesLines = false // busy now
        #expect(sessions.runInSelectedShell(SSHCommand(arguments: ["ssh", "db"]), for: Connection(name: "db", host: "db").id) == nil)
        #expect(hosts.all[0].lines == ["ssh web"])
    }

    @Test func newRunGetsNewSocketAndConnection() throws {
        let shell = sessions.openLocal(URL(filePath: "/tmp"))
        hosts.all[0].takesLines = true
        let a = Connection(name: "a", host: "a"), b = Connection(name: "b", host: "b")
        #expect(sessions.runInSelectedShell(SSHCommand(arguments: ["ssh", "a"]), for: a.id) == shell)
        hosts.all[0].uploadSocket = "/tmp/a.sock"
        #expect(sessions.fileSocket(for: a.id, preferring: shell) == "/tmp/a.sock")
        #expect(sessions.runInSelectedShell(SSHCommand(arguments: ["ssh", "b"]), for: b.id) == shell)
        hosts.all[0].uploadSocket = "/tmp/b.sock"
        let session = try #require(sessions.sessions.first)
        #expect(session.filesConnectionID == b.id)
        #expect(sessions.fileSocket(for: a.id, preferring: shell) == nil)
        #expect(sessions.fileSocket(for: b.id, preferring: nil) == "/tmp/b.sock")
        // Copies opened during the run of a keep their connection while this tab is open.
        #expect(session.connections == [a.id, b.id])
        #expect(TerminalSessions.lastTab(of: a.id, closing: shell, in: sessions.sessions))
    }

    @Test func aFilesLoginIsUsedWhileItsTabIsUp() {
        let web = Connection(name: "web", host: "web")
        let first = sessions.open(.terminal(SSHCommand(arguments: ["ssh", "web"])), for: web, color: nil)
        let second = sessions.open(.terminal(SSHCommand(arguments: ["ssh", "web"])), for: web, color: nil)
        hosts.all[0].uploadSocket = "/tmp/1.sock"
        hosts.all[1].uploadSocket = "/tmp/2.sock"
        #expect(first != second)
        #expect(sessions.fileSocket(for: web.id, over: "/tmp/1.sock", preferring: second) == "/tmp/1.sock")
        hosts.all[0].uploadSocket = nil
        #expect(sessions.fileSocket(for: web.id, over: "/tmp/1.sock", preferring: second) == "/tmp/2.sock")
    }

    @Test func drawerOpensOncePerLogin() throws {
        let shell = sessions.openLocal(URL(filePath: "/tmp"))
        hosts.all[0].takesLines = true
        let a = Connection(name: "a", host: "a"), b = Connection(name: "b", host: "b")
        let session = try #require(sessions.sessions.first)
        let settings = FilesSettings()
        sessions.openFilesOnLogin(settings)
        #expect(!session.filesShown) // no login yet
        #expect(sessions.runInSelectedShell(SSHCommand(arguments: ["ssh", "a"]), for: a.id) == shell)
        hosts.all[0].uploadSocket = "/tmp/a.sock"
        sessions.openFilesOnLogin(settings)
        #expect(session.filesShown)
        session.filesShown = false // the user hides it
        sessions.openFilesOnLogin(settings)
        #expect(!session.filesShown)
        #expect(sessions.runInSelectedShell(SSHCommand(arguments: ["ssh", "b"]), for: b.id) == shell)
        hosts.all[0].uploadSocket = "/tmp/b.sock"
        sessions.openFilesOnLogin(settings)
        #expect(session.filesShown) // the next login opens it again
    }

    @Test func drawerStaysShutWhenSettingsSaySo() throws {
        open("web")
        let session = try #require(sessions.sessions.first)
        hosts.all[0].uploadSocket = "/tmp/w.sock"
        sessions.openFilesOnLogin(FilesSettings(openOnConnect: false))
        #expect(!session.filesShown)
        sessions.openFilesOnLogin(FilesSettings(enabled: false))
        #expect(!session.filesShown)
    }

    @Test func filesConnectionNeedsLiveSocket() throws {
        open("web")
        let session = try #require(sessions.sessions.first)
        #expect(session.filesConnectionID == nil)
        hosts.all[0].uploadSocket = "/tmp/w.sock"
        #expect(session.filesConnectionID == session.connectionID)
    }

    @Test func aShellTabIsTitledForItsProgramElseItsFolder() throws {
        sessions.openLocal(URL(filePath: "/tmp"))
        let tab = try #require(sessions.sessions.first), host = try #require(hosts.all.first)
        #expect(tab.title == "tmp")
        host.runningProgram = "vim"
        sessions.follow(seen: nil)
        #expect(tab.title == "vim")
        // Back at the prompt after a cd: the folder it's in now.
        host.runningProgram = nil
        host.workingDirectory = "/usr/local/share"
        sessions.follow(seen: nil)
        #expect(tab.title == "share")
        // An ended tab keeps its last folder, whatever its host still says.
        host.runningProgram = "vim"
        host.exit(1)
        sessions.follow(seen: nil)
        #expect(tab.title == "share")
    }

    /// Follows once a second from `second`, redrawing the host's screen before each check when `working`.
    private func follow(_ host: FakeHost, seconds: Range<Int>, working: Bool, seen: TerminalSession.ID? = nil,
                        from start: ContinuousClock.Instant) -> [TerminalSession.ID] {
        seconds.flatMap { second in
            if working { host.redraw() }
            return sessions.follow(seen: seen, now: start + .seconds(second))
        }
    }

    @Test func anAgentsTabIsFollowedUntilTheAgentExits() throws {
        let start = ContinuousClock.now
        sessions.openLocal(URL(filePath: "/tmp"))
        let other = sessions.openLocal(URL(filePath: "/tmp"))
        let tab = try #require(sessions.sessions.first), host = try #require(hosts.all.first)
        #expect(tab.agentState == nil)
        host.runningProgram = "claude"
        host.workingDirectory = "/Users/someone/code/xpnd"
        host.terminalTitle = "◐ Fix the login"
        #expect(follow(host, seconds: 0..<4, working: true, from: start).isEmpty)
        #expect(tab.agentState == .working)
        #expect(tab.agentName == "claude")
        #expect(tab.agentTopic == "Fix the login")
        // Told apart by its folder; the glyph says it's an agent.
        #expect(tab.title == "xpnd")
        #expect(sessions.agentTabs.map(\.id) == [tab.id])
        // It stops: once the screen has been still for four seconds, the tab says so, once.
        #expect(follow(host, seconds: 4..<12, working: false, seen: other, from: start) == [tab.id])
        #expect(tab.agentState == .needsYou)
        // Selecting it (and looking) answers it.
        #expect(follow(host, seconds: 12..<13, working: false, seen: tab.id, from: start).isEmpty)
        #expect(tab.agentState == .idle)
        // The agent exits: an ordinary shell tab again.
        host.runningProgram = nil
        #expect(follow(host, seconds: 13..<14, working: false, from: start).isEmpty)
        #expect(tab.agentState == nil)
        #expect(tab.agentName == nil)
        #expect(tab.agentTopic == nil)
        #expect(sessions.agentTabs.isEmpty)
    }

    @Test func antigravityTabShowsFolderNameAndJoinsAgentsList() throws {
        let start = ContinuousClock.now
        sessions.openLocal(URL(filePath: "/tmp"))
        let tab = try #require(sessions.sessions.first), host = try #require(hosts.all.first)
        host.runningProgram = "agy"
        host.workingDirectory = "/Users/someone/code/xpnd"
        #expect(follow(host, seconds: 0..<4, working: true, from: start).isEmpty)
        #expect(tab.agentState == .working)
        #expect(tab.agentName == "agy")
        // Shows the directory name instead of "agy".
        #expect(tab.title == "xpnd")
        #expect(sessions.agentTabs.map(\.id) == [tab.id])
        // When agy exits, it goes back to an ordinary shell tab.
        host.runningProgram = nil
        #expect(follow(host, seconds: 4..<5, working: false, from: start).isEmpty)
        #expect(tab.agentState == nil)
        #expect(tab.agentName == nil)
        #expect(sessions.agentTabs.isEmpty)
    }

    @Test func anAgentOnAServerIsKnownByItsTitle() throws {
        let start = ContinuousClock.now
        let id = open("web")
        let tab = try #require(sessions.sessions.first { $0.id == id }), host = try #require(hosts.all.first)
        sessions.follow(seen: nil, now: start)
        #expect(tab.agentState == nil)
        host.terminalTitle = "✳ Claude Code"
        sessions.follow(seen: nil, now: start + .seconds(1))
        #expect(tab.agentName == "claude")
        #expect(tab.agentState == .idle)
        #expect(tab.title == "web")
        // Claude exits and clears its title.
        host.terminalTitle = nil
        sessions.follow(seen: nil, now: start + .seconds(2))
        #expect(tab.agentState == nil)
    }

    @Test func aShellAtItsPromptIgnoresAStaleAgentTitle() throws {
        sessions.openLocal(URL(filePath: "/tmp"))
        let tab = try #require(sessions.sessions.first), host = try #require(hosts.all.first)
        // ssh dropped mid-session: the title Claude set on the server is still there.
        host.terminalTitle = "✳ Claude Code"
        sessions.follow(seen: nil)
        #expect(tab.agentState == nil)
        host.runningProgram = "ssh"
        sessions.follow(seen: nil)
        #expect(tab.agentName == "claude")
        #expect(tab.title == "ssh")
    }

    @Test func aWatchedTabIsFollowedWhateverRunsInIt() throws {
        let start = ContinuousClock.now
        sessions.openLocal(URL(filePath: "/tmp"))
        let tab = try #require(sessions.sessions.first), host = try #require(hosts.all.first)
        host.runningProgram = "make"
        tab.watched = true
        #expect(follow(host, seconds: 0..<4, working: true, from: start).isEmpty)
        #expect(tab.agentState == .working)
        #expect(tab.agentName == nil)
        #expect(tab.title == "make")
        #expect(follow(host, seconds: 4..<12, working: false, from: start) == [tab.id])
        tab.watched = false
        sessions.follow(seen: nil, now: start + .seconds(12))
        #expect(tab.agentState == nil)
    }

    @Test func theLongestWaitingAgentIsSwitchedToOnceTypingStops() throws {
        let start = ContinuousClock.now
        let first = sessions.openLocal(URL(filePath: "/tmp")), second = sessions.openLocal(URL(filePath: "/tmp"))
        let third = sessions.openLocal(URL(filePath: "/tmp"))
        for host in hosts.all.prefix(2) { host.runningProgram = "claude" }
        // Both work for six seconds; the second then stops, two seconds before the first.
        for second in 0..<6 {
            hosts.all[1].redraw()
            _ = follow(hosts.all[0], seconds: second..<second + 1, working: true, from: start)
        }
        _ = follow(hosts.all[0], seconds: 6..<8, working: true, from: start)
        _ = follow(hosts.all[0], seconds: 8..<13, working: false, from: start)
        #expect(sessions.sessions.map(\.agentState) == [.needsYou, .needsYou, nil])
        #expect(sessions.selected == third)
        let now = start + .seconds(13)
        #expect(sessions.tabToSwitchTo(lastTyped: nil, now: now) == second)
        // Mid-command: not yet. Five seconds after the last key, it goes.
        #expect(sessions.tabToSwitchTo(lastTyped: now - .seconds(4), now: now) == nil)
        #expect(sessions.tabToSwitchTo(lastTyped: now - .seconds(5), now: now) == second)
        // Sitting on a tab that itself waits (xpnd isn't in front, so it wasn't seen): no hopping between them.
        sessions.selected = second
        #expect(sessions.tabToSwitchTo(lastTyped: nil, now: now) == nil)
        // Nothing waits: nothing to do.
        sessions.selected = third
        _ = sessions.follow(seen: first, now: now)
        _ = sessions.follow(seen: second, now: now + .seconds(1))
        #expect(sessions.tabToSwitchTo(lastTyped: nil, now: now + .seconds(1)) == nil)
    }

    @Test func theNotificationNamesTheAgentAndWhereItIs() {
        let known = AgentNotifier.text(agent: "claude", tab: "xpnd", topic: "Fix the login")
        #expect(known.title == "claude in xpnd needs you")
        #expect(known.body == "Fix the login")
        let watched = AgentNotifier.text(agent: nil, tab: "make", topic: nil)
        #expect(watched.title == "make needs you")
        #expect(watched.body == "")
    }

    @Test func theShellBelowOpensWhereTheTabIsAndTheKeyTogglesIt() throws {
        let folder = FileManager.default.temporaryDirectory
        let id = sessions.openLocal(URL(filePath: "/"))
        let tab = try #require(sessions.sessions.first)
        hosts.all[0].workingDirectory = folder.path // where the agent in it runs
        #expect(sessions.offersShellBelow(tab))
        // The key shows it, in that folder, and sends the keyboard there.
        #expect(sessions.toggleShellBelow(id, keyboardIsBelow: false) == true)
        #expect(tab.belowShown && tab.keyboardBelow)
        guard case .local(let directory)? = hosts.requests.last else { Issue.record("not a local shell"); return }
        #expect(directory.standardizedFileURL == folder.standardizedFileURL)
        // Pressed with the keyboard back in the agent: it goes below again, and nothing new starts.
        #expect(sessions.toggleShellBelow(id, keyboardIsBelow: false) == true)
        #expect(hosts.all.count == 2)
        // Pressed in the shell below: hidden, the keyboard back above, the shell still running.
        #expect(sessions.toggleShellBelow(id, keyboardIsBelow: true) == false)
        #expect(!tab.belowShown && !tab.keyboardBelow)
        #expect(tab.below != nil && !hosts.all[1].terminated)
        // And the same shell comes back.
        #expect(sessions.toggleShellBelow(id, keyboardIsBelow: false) == true)
        #expect(hosts.all.count == 2)
    }

    @Test func onAServerTheShellBelowRidesTheTabsLogin() throws {
        let id = open("web")
        let tab = try #require(sessions.sessions.first)
        // Not logged in yet: there is nothing to share.
        #expect(!sessions.offersShellBelow(tab))
        #expect(sessions.toggleShellBelow(id, keyboardIsBelow: false) == nil)
        #expect(hosts.all.count == 1)
        hosts.all[0].uploadSocket = "/tmp/xpnd-socket"
        #expect(sessions.toggleShellBelow(id, keyboardIsBelow: false) == true)
        #expect(hosts.requests.last == .serverShell(socket: "/tmp/xpnd-socket"))
        // A desktop has none.
        let desktop = openDesktop("pc")
        #expect(sessions.toggleShellBelow(desktop, keyboardIsBelow: false) == nil)
    }

    @Test func theShellBelowEndsWithItsOwnExitOrItsTab() throws {
        let id = sessions.openLocal(URL(filePath: "/tmp"))
        let tab = try #require(sessions.sessions.first)
        sessions.toggleShellBelow(id, keyboardIsBelow: false)
        // `exit` typed in it: the pane goes, and the key starts another.
        hosts.all[1].exit(0)
        #expect(tab.below == nil && !tab.belowShown && !tab.keyboardBelow)
        #expect(sessions.sessions.count == 1)
        sessions.toggleShellBelow(id, keyboardIsBelow: false)
        #expect(hosts.all.count == 3)
        // A busy shell below is asked about like a tab.
        hosts.all[0].needsCloseConfirmation = false
        hosts.all[2].needsCloseConfirmation = false
        #expect(sessions.confirmCount == 0)
        hosts.all[2].needsCloseConfirmation = true
        #expect(sessions.confirmCount == 1)
        // The tab's own shell ends: its companion goes with it.
        hosts.all[0].exit(1)
        #expect(hosts.all[2].terminated)
        #expect(tab.below == nil)
        // And closing a tab ends its shell below.
        let other = sessions.openLocal(URL(filePath: "/tmp"))
        sessions.toggleShellBelow(other, keyboardIsBelow: false)
        sessions.close(other)
        #expect(hosts.all.last?.terminated == true)
    }

    @Test func aConnectionNeverRunsInAnSSHTabOrWithNoSelection() {
        #expect(sessions.runInSelectedShell(SSHCommand(arguments: ["ssh", "web"]), for: Connection(name: "web", host: "web").id) == nil)
        open("web")
        hosts.all[0].takesLines = true // even if a host would take it, only a local tab is asked
        #expect(sessions.runInSelectedShell(SSHCommand(arguments: ["ssh", "db"]), for: Connection(name: "db", host: "db").id) == nil)
        #expect(hosts.all[0].lines.isEmpty)
    }

    @Test func aTabDroppedOnAnotherTakesItsPlace() {
        let (a, b, c) = (open("a"), open("b"), open("c"))
        sessions.move(a, onto: c)
        #expect(sessions.sessions.map(\.id) == [b, c, a])
        sessions.move(a, onto: b)
        #expect(sessions.sessions.map(\.id) == [a, b, c])
        sessions.move(b, onto: b)
        #expect(sessions.sessions.map(\.id) == [a, b, c])
        sessions.move(UUID(), onto: a) // a tab closed mid-drag
        #expect(sessions.sessions.map(\.id) == [a, b, c])
        #expect(sessions.selected == c) // moving selects nothing
    }

    @Test func aStepMovesPastTheNeighbourInTheListShown() {
        let (a, b, c) = (open("a"), open("b"), open("c"))
        sessions.move(a, by: 1)
        #expect(sessions.sessions.map(\.id) == [b, a, c])
        sessions.move(b, by: -1) // already first
        #expect(sessions.sessions.map(\.id) == [b, a, c])
        let shown = sessions.sessions.filter { $0.id != a } // a sidebar section without a
        sessions.move(b, by: 1, among: shown)
        #expect(sessions.sessions.map(\.id) == [a, c, b])
    }

    @Test func onlyTabsDoingSomethingAskBeforeTheyEnd() {
        open("web")
        sessions.openLocal(URL(filePath: "/tmp"))
        sessions.openLocal(URL(filePath: "/tmp"))
        hosts.all[1].needsCloseConfirmation = false // a shell at its prompt
        #expect(sessions.sessions.filter(\.isLive).count == 3 && sessions.confirmCount == 2)
        hosts.all[0].exit(1) // an ended tab asks nothing
        #expect(sessions.confirmCount == 1)
    }

    @Test func aLocalTabHasNoConnectionAndClosesWhenItsShellExits() throws {
        let ssh = open("web")
        let home = FileManager.default.homeDirectoryForCurrentUser
        let id = sessions.openLocal(home)
        let local = try #require(sessions.sessions.first { $0.id == id })
        #expect(local.name == "~" && local.connectionID == nil && local.kind == .terminal && sessions.selected == id)
        #expect(sessions.liveConnectionIDs.count == 1 && sessions.establishedConnectionIDs.count == 1)
        #expect(sessions.openLocal(URL(filePath: "/tmp")) != id)
        #expect(sessions.sessions.last?.name == "tmp")
        hosts.all[1].exit(0)
        #expect(!sessions.sessions.contains { $0.id == id } && sessions.sessions.contains { $0.id == ssh })
    }

    private let connectionX = Connection(name: "x", host: "x")
    private let connectionY = Connection(name: "y", host: "y")

    private func open(_ connection: Connection) -> TerminalSession.ID {
        sessions.open(.terminal(SSHCommand(arguments: ["ssh", connection.host])), for: connection, color: nil)
    }

    @Test func aShortcutTellsTheSelectedHostFirst() {
        open("x")
        open("y")
        var seen: [Int] = []
        sessions.shortcut { seen = hosts.all.map(\.commandUsed) }
        #expect(seen == [0, 1])
    }

    @Test func aShortcutWithNoTabsStillRuns() {
        var ran = false
        sessions.shortcut { ran = true }
        #expect(ran)
    }

    @Test func anSSHTabIsEstablishedWhileItRuns() {
        let x = sessions.open(.terminal(SSHCommand(arguments: ["ssh", "x"])), for: connectionX, color: nil)
        #expect(sessions.establishedConnectionIDs == [connectionX.id])
        hosts.all[0].exit(1)
        #expect(sessions.establishedConnectionIDs.isEmpty)
        sessions.close(x)
    }

    @Test func liveConnectionIDsFollowSessions() {
        let a = open(connectionX)
        _ = open(connectionY)
        #expect(sessions.liveConnectionIDs == [connectionX.id, connectionY.id])
        hosts.all[1].exit(1)
        #expect(sessions.liveConnectionIDs == [connectionX.id])
        sessions.close(a)
        #expect(sessions.liveConnectionIDs.isEmpty)
    }

    @Test func sessionForConnectionFindsTheLiveOne() {
        let first = open(connectionX)
        hosts.all[0].exit(1)
        let second = open(connectionX)
        #expect(sessions.session(for: connectionX.id)?.id == second)
        #expect(sessions.session(for: connectionY.id) == nil)
        sessions.close(second)
        #expect(sessions.session(for: connectionX.id)?.id == first) // an ended tab can still be shown
    }

    @Test func sessionForConnectionPrefersTheSelectedTab() {
        let first = open(connectionX)
        let second = open(connectionX)
        #expect(sessions.session(for: connectionX.id)?.id == second)
        sessions.selected = first
        #expect(sessions.session(for: connectionX.id)?.id == first)
    }

    @Test func aDesktopReconnectingByItselfShowsAsRunningAgain() {
        let id = openDesktop("win")
        hosts.all[0].disconnect("the network connection was lost")
        hosts.all[0].onReconnecting?()
        #expect(sessions.sessions.first { $0.id == id }?.state == .running)
        // So closing it now ends the session it started.
        sessions.close(id)
        #expect(hosts.all[0].terminated)
    }

    @Test func closingADisconnectedDesktopTerminatesIt() {
        let a = openDesktop("a")
        openDesktop("b")
        hosts.all[0].disconnect("the network connection was lost")
        hosts.all[1].disconnect("the network connection was lost")
        sessions.close(a) // its passwords live until terminate
        #expect(hosts.all[0].terminated)
        sessions.terminateAll()
        #expect(hosts.all[1].terminated)
    }

    @Test func anEndedTerminalIsNotTerminatedAgain() {
        let a = open("a")
        hosts.all[0].exit(1)
        sessions.close(a)
        #expect(!hosts.all[0].terminated)
    }

    @Test func openSelectsAndCountsLive() {
        open("a")
        let b = open("b")
        #expect(sessions.sessions.count == 2)
        #expect(sessions.selected == b)
        #expect(sessions.sessions.filter(\.isLive).count == 2)
    }

    @Test func cleanExitClosesAndSelectsNeighbour() {
        let a = open("a"), b = open("b"), c = open("c")
        sessions.selected = b
        hosts.all[1].exit(0)
        #expect(sessions.sessions.map(\.id) == [a, c])
        #expect(sessions.selected == c)
    }

    @Test func removingAnUnselectedTabKeepsTheSelection() {
        open("a")
        let b = open("b"), c = open("c")
        sessions.selected = b
        hosts.all[0].exit(0)
        #expect(sessions.selected == b)
        sessions.close(c)
        #expect(sessions.sessions.map(\.id) == [b])
        #expect(sessions.selected == b)
    }

    @Test func cleanExitOfSelectedLastTabSelectsPrevious() {
        open("a")
        let b = open("b"), c = open("c")
        #expect(sessions.selected == c)
        hosts.all[2].exit(0)
        #expect(sessions.selected == b)
    }

    @Test func lastCleanExitLeavesNoSelection() {
        open("a")
        hosts.all[0].exit(0)
        #expect(sessions.sessions.isEmpty)
        #expect(sessions.selected == nil)
    }

    @Test func errorExitKeepsTheTab() {
        open("a")
        hosts.all[0].exit(255)
        #expect(sessions.sessions.first?.state == .ended(255))
        #expect(sessions.sessions.filter(\.isLive).count == 0)
    }

    @Test func signalExitIsEndedNil() {
        open("a")
        hosts.all[0].exit(nil)
        #expect(sessions.sessions.first?.state == .ended(nil))
    }

    @Test func closeTerminatesLiveOnly() {
        let a = open("a"), b = open("b")
        hosts.all[1].exit(1)
        sessions.close(a)
        sessions.close(b)
        #expect(hosts.all[0].terminated)
        #expect(!hosts.all[1].terminated)
        #expect(sessions.sessions.isEmpty)
    }

    @Test func exitAfterCloseIsIgnored() {
        open("a")
        let b = open("b")
        sessions.close(sessions.sessions[0].id)
        hosts.all[0].exit(0)
        #expect(sessions.sessions.map(\.id) == [b])
    }

    @Test func terminateAllClears() {
        open("a"); open("b"); open("c")
        hosts.all[2].exit(1)
        sessions.terminateAll()
        #expect(hosts.all[0].terminated && hosts.all[1].terminated)
        #expect(!hosts.all[2].terminated)
        #expect(sessions.sessions.isEmpty)
        #expect(sessions.selected == nil)
    }

    @Test func openKeepsTheKind() {
        open("a")
        openDesktop("b")
        #expect(sessions.sessions.map(\.kind) == [.terminal, .remoteDesktop])
    }

    @Test func disconnectedWithReasonKeepsTheTab() {
        open("a")
        openDesktop("b")
        hosts.all[1].disconnect("logon failed")
        #expect(sessions.sessions.count == 2)
        #expect(sessions.sessions[1].state == .disconnected("logon failed"))
        #expect(sessions.sessions.filter(\.isLive).count == 1)
    }

    @Test func cleanDisconnectClosesTheTab() {
        let a = open("a")
        openDesktop("b")
        hosts.all[1].disconnect(nil)
        #expect(sessions.sessions.map(\.id) == [a])
        #expect(sessions.selected == a)
    }

    @Test func reconnectAsksTheHost() {
        let b = openDesktop("b")
        hosts.all[0].disconnect("the connection timed out")
        sessions.reconnect(b)
        #expect(hosts.all[0].reconnects == 1)
        #expect(sessions.sessions[0].state == .running)
        #expect(sessions.sessions.filter(\.isLive).count == 1)
        // Only a disconnected tab reconnects.
        sessions.reconnect(b)
        #expect(hosts.all[0].reconnects == 1)
    }

    @Test func aReconnectThatFailsAtOnceStaysDisconnected() {
        let b = openDesktop("b")
        let host = hosts.all[0]
        host.disconnect("the connection timed out")
        host.onReconnect = { [unowned host] in host.disconnect("the connection timed out") }
        sessions.reconnect(b)
        #expect(sessions.sessions[0].state == .disconnected("the connection timed out"))
    }

    @Test func terminateQuestionPluralises() {
        #expect(TerminalSessions.terminateQuestion(count: 1) == "Terminate 1 session?")
        #expect(TerminalSessions.terminateQuestion(count: 3) == "Terminate 3 sessions?")
    }

    @Test func automaticOfferSendsOnceThePromptShows() async throws {
        open("a")
        let host = hosts.all[0]
        let offer = Task { await sessions.offer("Password", password: "pw", in: sessions.sessions[0].id, automatic: true) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(host.sent.isEmpty)
        host.atPrompt = true
        #expect(await offer.value)
        #expect(host.sent == ["pw"])
        #expect(sessions.sessions[0].passwordOffer == nil)
    }

    /// A prompt that shows up later may be another login's, such as `ssh other` in a root shell that needed no sudo password.
    @Test func anAutomaticOfferStopsSendingByItselfAfterItsWindow() async throws {
        open("a")
        let host = hosts.all[0]
        let id = sessions.sessions[0].id
        let offer = Task { await sessions.offer("Password", password: "pw", in: id, automatic: true, automaticWindow: .milliseconds(100)) }
        try await Task.sleep(for: .milliseconds(600))
        host.atPrompt = true
        try await Task.sleep(for: .milliseconds(600))
        #expect(host.sent.isEmpty)
        let pending = try #require(sessions.sessions[0].passwordOffer)
        #expect(!pending.automatic)
        #expect(pending.send(through: host))
        #expect(await offer.value)
    }

    @Test func clickOfferWaitsForTheClickAndCancelSendsNothing() async throws {
        open("a")
        let host = hosts.all[0]
        host.atPrompt = true
        let offer = Task { await sessions.offer("Password", password: "pw", in: sessions.sessions[0].id, automatic: false) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(host.sent.isEmpty)
        sessions.sessions[0].passwordOffer?.finish(sent: false)
        #expect(await offer.value == false)
        #expect(host.sent.isEmpty)
    }

    /// A duplicated tab is a second tab of one connection: the password is for the one that just opened.
    @Test func anOfferGoesToTheTabThatAskedNotAnotherTabOfItsConnection() async throws {
        let connection = Connection(name: "a", host: "a")
        let older = sessions.open(.terminal(SSHCommand(arguments: ["ssh", "a"])), for: connection, color: nil)
        let newer = sessions.open(.terminal(SSHCommand(arguments: ["ssh", "a"])), for: connection, color: nil)
        sessions.selected = older
        let offer = Task { await sessions.offer("Password", password: "pw", in: newer, automatic: false) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(sessions.sessions[0].passwordOffer == nil)
        let pending = try #require(sessions.sessions[1].passwordOffer)
        pending.finish(sent: false)
        #expect(await offer.value == false)
    }

    /// "⌘V at the prompt" over another tab of the connection, sitting at a shell prompt, would paste the password as a command.
    @Test func theCopiedNoticeShowsOverTheTabThatAsked() {
        let connection = Connection(name: "a", host: "a")
        let older = sessions.open(.terminal(SSHCommand(arguments: ["ssh", "a"])), for: connection, color: nil)
        let newer = sessions.open(.terminal(SSHCommand(arguments: ["ssh", "a"])), for: connection, color: nil)
        sessions.selected = older
        sessions.showCopied("Password copied", in: newer)
        #expect(sessions.sessions[0].copiedNotice == nil)
        #expect(sessions.sessions[1].copiedNotice?.0 == "Password copied")
    }

    /// The first tab's banner would offer the second server's password, which is what the clipboard holds now.
    @Test func aSecondCopyTakesTheFirstTabsNoticeDown() {
        let first = sessions.open(.terminal(SSHCommand(arguments: ["ssh", "a"])), for: Connection(name: "a", host: "a"), color: nil)
        let second = sessions.open(.terminal(SSHCommand(arguments: ["ssh", "b"])), for: Connection(name: "b", host: "b"), color: nil)
        sessions.showCopied("Password copied", in: first)
        sessions.showCopied("Password copied", in: second)
        #expect(sessions.sessions[0].copiedNotice == nil)
        #expect(sessions.sessions[1].copiedNotice?.text == "Password copied")
        // A connect in an external terminal copies too: no banner may offer its password.
        sessions.showCopied("Password copied", in: nil)
        #expect(sessions.sessions[1].copiedNotice == nil)
    }

    /// Otherwise the password waits in memory, and the watcher keeps trying the dead tab, for a minute.
    @Test func closingATabEndsItsOffer() async throws {
        let id = open("a")
        let offer = Task { await sessions.offer("Password", password: "pw", in: id, automatic: true) }
        try await Task.sleep(for: .milliseconds(50))
        let pending = try #require(sessions.sessions[0].passwordOffer)
        sessions.close(id)
        #expect(pending.isFinished)
        #expect(await offer.value == false)
        #expect(hosts.all[0].sent.isEmpty)
    }

    @Test func anOfferForATabThatIsGoneIsRefused() async {
        let id = open("a")
        sessions.close(id)
        #expect(await sessions.offer("Password", password: "pw", in: id, automatic: true) == false)
    }

    @Test func clickSendsOnlyAtAPrompt() async throws {
        open("a")
        let host = hosts.all[0]
        let offer = Task { await sessions.offer("Password", password: "pw", in: sessions.sessions[0].id, automatic: false) }
        try await Task.sleep(for: .milliseconds(50))
        let pending = try #require(sessions.sessions[0].passwordOffer)
        #expect(!pending.send(through: host))
        host.atPrompt = true
        #expect(pending.send(through: host))
        #expect(await offer.value)
        #expect(host.sent == ["pw"])
    }

    /// Through a jump host the bastion asks first: the automatic send waits for the target's prompt; a click doesn't.
    @Test func anAutomaticOfferForAHostSkipsAnotherHostsPrompt() async throws {
        open("a")
        let host = hosts.all[0]
        let id = sessions.sessions[0].id
        host.atPrompt = true
        host.promptFor = "bastion"
        let offer = Task { await sessions.offer("Password", password: "pw", in: id, automatic: true, onlyFor: "web1") }
        try await Task.sleep(for: .milliseconds(400))
        #expect(host.sent.isEmpty)
        host.promptFor = "web1"
        #expect(await offer.value)
        #expect(host.sent == ["pw"])

        host.atPrompt = true
        host.promptFor = "bastion"
        let click = Task { await sessions.offer("Password", password: "pw2", in: id, automatic: false, onlyFor: "web1") }
        try await Task.sleep(for: .milliseconds(100))
        sessions.sessions[0].passwordOffer?.send(through: host)
        #expect(await click.value)
        #expect(host.sent == ["pw", "pw2"])
    }

    @Test func promptHostIsTheOneOpenSSHNames() {
        #expect(GhosttyTerminalHost.promptHost("jesse@web1.example.com's password: ") == "web1.example.com")
        #expect(GhosttyTerminalHost.promptHost("(jesse@10.0.0.5) Password: ") == "10.0.0.5")
        #expect(GhosttyTerminalHost.promptHost("Password:") == nil)
        #expect(GhosttyTerminalHost.promptHost("[sudo] password for jesse:") == nil)
    }

    @Test func passwordPrompts() {
        for line in ["[sudo] password for jesse:", "jesse@web1's password: ", "Password:", "Enter password:",
                     "[sudo] Passwort für jesse:", "Mot de passe :", "[sudo] jesse のパスワード:", "Пароль:"] {
            #expect(GhosttyTerminalHost.isPasswordPrompt(line), "\(line)")
        }
        for line in ["jesse@web1:~$ ", "Enter passphrase for key '/id':", "password", "$ cat password.txt"] {
            #expect(!GhosttyTerminalHost.isPasswordPrompt(line), "\(line)")
        }
    }

    @Test func openReplacingAnEndedTabKeepsItsPosition() {
        let a = open("a"), b = open("b"), c = open("c")
        hosts.all[1].exit(255)
        let new = sessions.open(.terminal(SSHCommand(arguments: ["ssh", "b"])), for: Connection(name: "b", host: "b"), color: nil,
                                replacing: b)
        #expect(sessions.sessions.map(\.id) == [a, new, c])
        #expect(sessions.selected == new)
    }

    @Test func openReplacingALiveTabAppends() {
        let a = open("a")
        let new = sessions.open(.terminal(SSHCommand(arguments: ["ssh", "a"])), for: Connection(name: "a", host: "a"), color: nil,
                                replacing: a)
        #expect(sessions.sessions.map(\.id) == [a, new])
        #expect(sessions.sessions.filter(\.isLive).count == 2)
    }

    @Test func endedTextNamesWhatHappened() {
        #expect(TerminalSessions.endedText(255) == "ssh couldn't connect (see the message above)")
        #expect(TerminalSessions.endedText(1) == "Session ended (exit 1)")
        #expect(TerminalSessions.endedText(nil) == "Session ended (signal)")
    }

    @Test func reconnectOpensTheNextConnectInTheEndedTabsPlace() {
        let x = open(connectionX), y = open(connectionY)
        hosts.all[0].exit(255)
        sessions.replaceOnNextOpen(x)
        let other = open(connectionY) // another connection's connect leaves the ended tab alone
        let again = open(connectionX)
        #expect(sessions.sessions.map(\.id) == [again, y, other])
    }

    // MARK: Past sessions

    @Test func pastSessionsOpen() {
        #expect(!PastSessionsRule.opens(mode: .automatic, oldFolder: nil, newFolder: "/a", count: 3, isSelected: true))
        #expect(PastSessionsRule.opens(mode: .automatic, oldFolder: "/a", newFolder: "/b", count: 3, isSelected: true))
        #expect(!PastSessionsRule.opens(mode: .automatic, oldFolder: "/a", newFolder: "/b", count: 0, isSelected: true))
        #expect(!PastSessionsRule.opens(mode: .automatic, oldFolder: "/a", newFolder: "/b", count: 3, isSelected: false))
        for mode in [PastSessionsMode.button, .hover, .off] {
            #expect(!PastSessionsRule.opens(mode: mode, oldFolder: "/a", newFolder: "/b", count: 3, isSelected: true))
        }
    }

    @Test func pastSessionsHide() {
        let t = ContinuousClock.now
        #expect(PastSessionsRule.hides(mode: .automatic, shownAt: t, lastKey: t + .seconds(1), lastClick: nil))
        #expect(!PastSessionsRule.hides(mode: .automatic, shownAt: t, lastKey: t - .seconds(1), lastClick: nil))
        #expect(PastSessionsRule.hides(mode: .button, shownAt: t, lastKey: nil, lastClick: t + .seconds(1)))
        #expect(!PastSessionsRule.hides(mode: .hover, shownAt: t, lastKey: t + .seconds(1), lastClick: nil))
        #expect(!PastSessionsRule.hides(mode: .automatic, shownAt: nil, lastKey: t, lastClick: t))
    }

    /// A fake `~/.claude` with one session for `folder`.
    private func claudeRoot(folder: String, modified: Date = .now) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "claude-\(UUID().uuidString)")
        let projects = ClaudeSessions.projectFolder(for: folder, root: root)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let url = projects.appending(path: "\(UUID().uuidString.lowercased()).jsonl")
        try Data(#"{"type":"user"}"#.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return root
    }

    /// A fake `~/.gemini/antigravity-cli` with one session for `folder`.
    private func antigravityRoot(folder: String, id: UUID = UUID(), title: String = "Agy task",
                                 modified: String = "2027-01-01 14:00:00+00:00") throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "agy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var db: OpaquePointer?
        #expect(sqlite3_open(root.appending(path: "conversation_summaries.db").path, &db) == SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }
        let create = """
            CREATE TABLE conversation_summaries (
                conversation_id text PRIMARY KEY, title text NOT NULL DEFAULT "",
                step_count integer NOT NULL DEFAULT 0, last_modified_time datetime NOT NULL,
                workspace_uris text NOT NULL, non_top_level numeric NOT NULL DEFAULT false
            );
            """
        #expect(sqlite3_exec(db, create, nil, nil, nil) == SQLITE_OK)
        let uri = URL(filePath: folder).absoluteString
        let urisJSON = String(decoding: try JSONSerialization.data(withJSONObject: [uri]), as: UTF8.self)
        let sql = "INSERT INTO conversation_summaries VALUES (?, ?, 3, ?, ?, 0);"
        var stmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let name = id.uuidString.lowercased()
        sqlite3_bind_text(stmt, 1, name, -1, transient)
        sqlite3_bind_text(stmt, 2, title, -1, transient)
        sqlite3_bind_text(stmt, 3, modified, -1, transient)
        sqlite3_bind_text(stmt, 4, urisJSON, -1, transient)
        #expect(sqlite3_step(stmt) == SQLITE_DONE)
        let conversations = root.appending(path: "conversations", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        try Data("db".utf8).write(to: conversations.appending(path: "\(name).db"))
        return root
    }

    @Test func cdIntoAFolderWithSessionsOffersThem() async throws {
        sessions.claudeRoot = try claudeRoot(folder: "/b")
        sessions.openLocal(URL(filePath: "/a"))
        let session = try #require(sessions.selectedSession)
        hosts.all[0].workingDirectory = "/a"
        sessions.followPastSessions(mode: .automatic)
        await session.pastSessionsLoad?.value
        #expect(session.pastSessions.isEmpty && !session.pastSessionsShown)
        hosts.all[0].workingDirectory = "/b"
        sessions.followPastSessions(mode: .automatic)
        await session.pastSessionsLoad?.value
        #expect(session.pastSessions.count == 1 && session.pastSessionsShown)
        hosts.all[0].lastInput = .now + .seconds(1)
        sessions.followPastSessions(mode: .automatic)
        #expect(!session.pastSessionsShown)
    }

    @Test func aTabsFirstFolderOnlyLoads() async throws {
        sessions.claudeRoot = try claudeRoot(folder: "/b")
        sessions.openLocal(URL(filePath: "/b"))
        let session = try #require(sessions.selectedSession)
        hosts.all[0].workingDirectory = "/b"
        sessions.followPastSessions(mode: .automatic)
        await session.pastSessionsLoad?.value
        #expect(session.pastSessions.count == 1 && !session.pastSessionsShown)
    }

    @Test func busyOrRemoteOrOffShowsNothing() async throws {
        sessions.claudeRoot = try claudeRoot(folder: "/b")
        sessions.openLocal(URL(filePath: "/b"))
        let session = try #require(sessions.selectedSession)
        hosts.all[0].workingDirectory = "/b"
        sessions.followPastSessions(mode: .automatic)
        await session.pastSessionsLoad?.value
        hosts.all[0].runningProgram = "claude"
        sessions.follow(seen: nil)
        sessions.followPastSessions(mode: .automatic)
        #expect(session.pastSessions.isEmpty)
        hosts.all[0].runningProgram = nil
        sessions.follow(seen: nil)
        sessions.followPastSessions(mode: .off)
        await session.pastSessionsLoad?.value
        #expect(session.pastSessions.isEmpty && session.pastSessionsLoad == nil)
        open("web")
        hosts.all[1].workingDirectory = "/b"
        sessions.followPastSessions(mode: .automatic)
        #expect(sessions.selectedSession?.pastSessionsLoad == nil)
    }

    @Test func openingThePanelReadsTheFolderAgain() async throws {
        let root = try claudeRoot(folder: "/b")
        sessions.claudeRoot = root
        sessions.openLocal(URL(filePath: "/b"))
        let session = try #require(sessions.selectedSession)
        hosts.all[0].workingDirectory = "/b"
        sessions.followPastSessions(mode: .button)
        await session.pastSessionsLoad?.value
        #expect(session.pastSessions.count == 1)
        let projects = ClaudeSessions.projectFolder(for: "/b", root: root)
        try Data(#"{"type":"user"}"#.utf8).write(to: projects.appending(path: "\(UUID().uuidString.lowercased()).jsonl"))
        sessions.showPastSessions(true, in: session)
        await session.pastSessionsLoad?.value
        #expect(session.pastSessions.count == 2 && session.pastSessionsShown)
    }

    @Test func closeQuestionOffersDontAskAgain() {
        let alert = terminateAlert(count: 1, suppressible: true)
        #expect(alert.showsSuppressionButton && alert.suppressionButton?.title == "Don't ask again")
        #expect(!terminateAlert(count: 2, suppressible: false).showsSuppressionButton)
    }

    @Test func resumeTypesTheCommandWithoutASocket() throws {
        sessions.openLocal(URL(filePath: "/a"))
        let session = try #require(sessions.selectedSession)
        hosts.all[0].takesLines = true
        session.pastSessionsShown = true
        let id = UUID()
        #expect(sessions.resume(id, in: session))
        #expect(sessions.resume(nil, in: session))
        #expect(hosts.all[0].lines == ["claude --resume \(id.uuidString.lowercased())", "claude --continue"])
        #expect(hosts.all[0].installedSockets == [false, false])
        #expect(!session.pastSessionsShown)
    }

    /// Listed as closed, then opened in another tab before the click: not resumed twice, and the list shows it open.
    @Test func resumeRefusesASessionOpenedSince() async throws {
        let root = try claudeRoot(folder: "/b")
        sessions.claudeRoot = root
        sessions.openLocal(URL(filePath: "/b"))
        let session = try #require(sessions.selectedSession)
        hosts.all[0].workingDirectory = "/b"
        hosts.all[0].takesLines = true
        sessions.followPastSessions(mode: .automatic)
        await session.pastSessionsLoad?.value
        let id = try #require(session.pastSessions.first?.id)
        let pid = ProcessInfo.processInfo.processIdentifier
        let running = root.appending(path: "sessions")
        try FileManager.default.createDirectory(at: running, withIntermediateDirectories: true)
        try Data(#"{"pid":\#(pid),"sessionId":"\#(id.uuidString.lowercased())","cwd":"/b"}"#.utf8)
            .write(to: running.appending(path: "\(pid).json"))
        #expect(!sessions.resume(id, in: session))
        #expect(!sessions.resume(nil, in: session))
        #expect(hosts.all[0].lines.isEmpty)
        await session.pastSessionsLoad?.value
        #expect(session.pastSessions.first?.isOpen == true)
    }

    @Test func trashingAPastSessionReloads() async throws {
        let root = try claudeRoot(folder: "/b")
        sessions.claudeRoot = root
        var trashed: [URL] = []
        sessions.trashItem = { trashed.append($0); try FileManager.default.removeItem(at: $0) }
        sessions.openLocal(URL(filePath: "/b"))
        let session = try #require(sessions.selectedSession)
        hosts.all[0].workingDirectory = "/b"
        sessions.followPastSessions(mode: .automatic)
        await session.pastSessionsLoad?.value
        let id = try #require(session.pastSessions.first?.id)
        sessions.trashPastSession(id, in: session)
        await session.pastSessionsLoad?.value
        #expect(trashed.count == 1 && session.pastSessions.isEmpty)
    }

    @Test func antigravityAndClaudePastSessionsMergeResumeAndTrash() async throws {
        let agyID = UUID()
        let emptyClaude = FileManager.default.temporaryDirectory.appending(path: "empty-claude-\(UUID().uuidString)")
        sessions.claudeRoot = try claudeRoot(folder: "/b", modified: Date(timeIntervalSince1970: 1_700_000_000))
        sessions.antigravityRoot = try antigravityRoot(folder: "/b", id: agyID, title: "Agy session",
                                                       modified: "2027-01-01 14:00:00+00:00")
        let openAgy = OSAllocatedUnfairLock(initialState: Set<UUID>())
        sessions.isAntigravityOpen = { _, id in openAgy.withLock { $0.contains(id) } }
        var trashed: [URL] = []
        sessions.trashItem = { trashed.append($0); try FileManager.default.removeItem(at: $0) }

        sessions.openLocal(URL(filePath: "/a"))
        let session = try #require(sessions.selectedSession)
        hosts.all[0].workingDirectory = "/a"
        hosts.all[0].takesLines = true
        sessions.followPastSessions(mode: .automatic)
        await session.pastSessionsLoad?.value
        #expect(session.pastSessions.isEmpty)

        // cd into /b loads both agents, newest first (Antigravity is newer here).
        hosts.all[0].workingDirectory = "/b"
        sessions.followPastSessions(mode: .automatic)
        await session.pastSessionsLoad?.value
        #expect(session.pastSessions.count == 2 && session.pastSessionsShown)
        #expect(PastSessionsPanel.agents(in: session.pastSessions) == [.agy, .claude])

        // Resuming Antigravity types agy commands without installing a socket.
        #expect(sessions.resume(agyID, agent: .agy, in: session))
        #expect(sessions.resume(nil, agent: .agy, in: session))
        #expect(hosts.all[0].lines == ["agy --resume \(agyID.uuidString.lowercased())", "agy --continue"])
        #expect(hosts.all[0].installedSockets == [false, false])

        // If the Antigravity session opens meanwhile, resuming it is refused and Claude's still works.
        openAgy.withLock { $0 = [agyID] }
        #expect(!sessions.resume(agyID, agent: .agy, in: session))
        #expect(!sessions.resume(nil, agent: .agy, in: session))
        await session.pastSessionsLoad?.value
        #expect(session.pastSessions.first(where: { $0.id == agyID })?.isOpen == true)
        #expect(sessions.resume(nil, agent: .claude, in: session))
        #expect(hosts.all[0].lines.last == "claude --continue")

        // Trashing only Antigravity clears it while leaving Claude's session intact.
        openAgy.withLock { $0 = [] }
        sessions.showPastSessions(true, in: session)
        await session.pastSessionsLoad?.value
        sessions.trashAllPastSessions(for: .agy, in: session)
        await session.pastSessionsLoad?.value
        #expect(session.pastSessions.map(\.agent) == [.claude])
        #expect(trashed.contains { $0.lastPathComponent == "\(agyID.uuidString.lowercased()).db" })

        // With no Claude root, a folder with only Antigravity sessions still shows them.
        sessions.claudeRoot = emptyClaude
        sessions.antigravityRoot = try antigravityRoot(folder: "/c")
        hosts.all[0].workingDirectory = "/c"
        sessions.followPastSessions(mode: .automatic)
        await session.pastSessionsLoad?.value
        #expect(session.pastSessions.map(\.agent) == [.agy])
    }
}
