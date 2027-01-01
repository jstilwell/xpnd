import AppKit
import Observation

/// How a built-in tab gets its login and sudo passwords: the clipboard, or written straight into
/// the session at a password prompt, on a click or as soon as the prompt shows.
enum TabPasswordMode: String, CaseIterable, Sendable {
    case clipboard, sendOnClick, sendAutomatically
}

/// What a tab opens: an SSH command in a terminal, or a Windows desktop. The passwords are handed to
/// the desktop's session and kept nowhere else.
enum TabRequest: Equatable {
    case terminal(SSHCommand)
    case remoteDesktop(RDPSessionConfig, password: String, gatewayPassword: String?)
    /// The user's login shell in `directory`, with no connection.
    case local(directory: URL)
    /// Another shell on the server a tab is logged in to, over that tab's own connection-sharing socket.
    case serverShell(socket: String)

    var kind: TerminalSession.Kind {
        if case .remoteDesktop = self { .remoteDesktop } else { .terminal }
    }
}

/// What a session runs in: its view and process (or connection). The live ones wrap libghostty and FreeRDP.
@MainActor protocol TerminalHost: AnyObject {
    var view: NSView { get }
    /// The view in `view` that takes the keyboard.
    var focusView: NSView { get }
    /// Called once, on the main actor: exit status 0–255, or nil for a signal or a failed start.
    var onExit: ((Int32?) -> Void)? { get set }
    /// A remote desktop's end, on the main actor: nil when clean, else the reason to show. May come
    /// again after `reconnect`.
    var onDisconnect: ((String?) -> Void)? { get set }
    /// A remote desktop is connecting again, whoever asked: the tab's Reconnect or the notch.
    var onReconnecting: (() -> Void)? { get set }
    func terminate()
    func apply(_ settings: BuiltInTerminalSettings)
    /// Connects again after a disconnect.
    func reconnect()
    /// A shortcut of xpnd's used the ⌘ held down: a remote desktop mustn't take its release as a tap.
    func noteCommandUsed()
    /// The session is up, not just trying: a terminal's shell runs at once, a desktop has to connect.
    var isEstablished: Bool { get }
    /// Writes `password` and Return into the session, only at a password prompt that hasn't had one, and with
    /// `onlyFor` set, only at one that names that host (`user@host's password:`); false otherwise.
    func sendPassword(_ password: String, onlyFor host: String?) -> Bool
    /// Whether ending it should be confirmed: false for a local shell at its prompt.
    var needsCloseConfirmation: Bool { get }
    /// Types `line` and Return into a local shell at its prompt; false (and nothing typed) otherwise.
    func run(_ line: String, installsSocket: Bool) -> Bool
    /// `command` as this tab runs it: sharing its login for uploads (`SSHUpload`) when it can.
    func sharing(_ command: SSHCommand) -> SSHCommand
    /// The socket of the login an upload can share, while it's up; nil otherwise.
    var uploadSocket: String? { get }
    /// Files dropped on `view`, when `uploadSocket` let it take them.
    var onDropFiles: (([URL]) -> Void)? { get set }
    /// An image file whose path went into a local shell, pasted (⌘V) or dropped.
    var onImage: ((URL) -> Void)? { get set }
    /// The program a local shell is running, for the tab's title; nil at its prompt, and for every other tab.
    var runningProgram: String? { get }
    /// The folder a local shell, or the program running in it, is in now; nil for every other tab.
    var workingDirectory: String? { get }
    /// The title the terminal's program set for itself (OSC 0/2); nil for none.
    var terminalTitle: String? { get }
    /// The screen as it is now, to tell whether it changes (`AgentWatch`); nil when it can't be read.
    func screenSnapshot() -> ScreenSnapshot?
    /// When a key last went into the terminal.
    var lastInput: ContinuousClock.Instant? { get }
    /// When the terminal was last clicked.
    var lastClick: ContinuousClock.Instant? { get }
}

extension TerminalHost {
    var onDisconnect: ((String?) -> Void)? {
        get { nil }
        set {}
    }

    var onReconnecting: (() -> Void)? {
        get { nil }
        set {}
    }

    var focusView: NSView { view }
    func reconnect() {}
    func noteCommandUsed() {}
    var isEstablished: Bool { true }
    func sendPassword(_ password: String, onlyFor host: String?) -> Bool { false }
    var needsCloseConfirmation: Bool { true }
    func run(_ line: String, installsSocket: Bool) -> Bool { false }
    func sharing(_ command: SSHCommand) -> SSHCommand { command }
    var uploadSocket: String? { nil }
    var runningProgram: String? { nil }
    var workingDirectory: String? { nil }
    var terminalTitle: String? { nil }
    func screenSnapshot() -> ScreenSnapshot? { nil }
    var lastInput: ContinuousClock.Instant? { nil }
    var lastClick: ContinuousClock.Instant? { nil }

    var onDropFiles: (([URL]) -> Void)? {
        get { nil }
        set {}
    }

    var onImage: ((URL) -> Void)? {
        get { nil }
        set {}
    }
}

/// A password waiting to go into a tab. Ends once: sent, cancelled, superseded, or after `lifetime`.
@MainActor @Observable final class PasswordOffer {
    static let lifetime: Duration = .seconds(60)
    /// How long an automatic offer types at a prompt by itself; after that it waits for a click. The prompt it's for
    /// is normally up by then, and a later one may be another login's (`ssh other` in a NOPASSWD root shell).
    static let automaticWindow: Duration = .seconds(15)
    let label: String
    /// Set for a login through a jump host: sending by itself, it goes only to a prompt naming this host, never the
    /// jump host's own. A click sends anywhere: the user sees which prompt it is.
    let onlyFor: String?
    /// True while it sends by itself at the next prompt.
    fileprivate(set) var automatic: Bool
    let until = Date.now + TimeInterval(lifetime.components.seconds)
    /// Why the last click didn't send.
    var problem: String?
    private(set) var outcome: Bool?
    @ObservationIgnored private var password: String?
    @ObservationIgnored private var waiter: CheckedContinuation<Bool, Never>?

    init(label: String, password: String, automatic: Bool, onlyFor: String? = nil) {
        self.label = label
        self.onlyFor = onlyFor
        self.password = password
        self.automatic = automatic
    }

    var isFinished: Bool { outcome != nil }

    /// True if the host took it. `byItself`: the automatic send, which keeps to `onlyFor`.
    @discardableResult
    func send(through host: any TerminalHost, byItself: Bool = false) -> Bool {
        guard let password, host.sendPassword(password, onlyFor: byItself ? onlyFor : nil) else { return false }
        finish(sent: true)
        return true
    }

    /// Drops the password and wakes `result()`.
    func finish(sent: Bool) {
        guard outcome == nil else { return }
        outcome = sent
        password = nil
        waiter?.resume(returning: sent)
        waiter = nil
    }

    func result() async -> Bool {
        if let outcome { return outcome }
        return await withCheckedContinuation { waiter = $0 }
    }
}

@MainActor @Observable final class TerminalSession: Identifiable {
    enum Kind: Equatable { case terminal, remoteDesktop }
    enum State: Equatable { case running, ended(Int32?), disconnected(String) }

    let id = UUID()
    let kind: Kind
    /// nil for a local shell.
    let connectionID: Connection.ID?
    /// The connection the shell tab's current ssh run was started for.
    /// Only meaningful while `host.uploadSocket` is non-nil: it isn't cleared when the run ends.
    var runConnectionID: Connection.ID?
    /// Every connection this shell tab has run: copies opened during an earlier run keep their connection while the
    /// tab is open, so their saves wait for it rather than being deleted.
    var ranConnections: Set<Connection.ID> = []
    /// The connections whose copies this tab keeps: its own, or every one it has run.
    var connections: Set<Connection.ID> { connectionID.map { [$0] } ?? ranConnections }
    /// The connection whose files this tab can show: nil unless its ssh is up (a shell tab's run may be over).
    var filesConnectionID: Connection.ID? {
        kind == .terminal && host.uploadSocket != nil ? connectionID ?? runConnectionID : nil
    }
    let name: String
    /// What a shell tab is running now (`TerminalSessions.follow`); nil at its prompt.
    fileprivate(set) var program: String?
    /// The folder a shell tab is in now, as a name ("~" for home); nil until it's read, and for every other tab.
    fileprivate(set) var place: String?
    /// The tab's label: a program other than its agent (`vim`, `ssh`), as other terminals show it, else where it
    /// is. Agents are told apart by their folders, and the tab's glyph says there is one.
    var title: String {
        if let program, program != agentName { return program }
        return place ?? name
    }

    /// The shell below this tab's terminal (⌘J): a second one in the same place, for a command beside an agent.
    /// It lives while hidden, and ends with the tab or its own `exit`.
    fileprivate(set) var below: (any TerminalHost)?
    fileprivate(set) var belowShown = false
    /// Where the keyboard goes when this tab is next shown: the shell below, else its own terminal.
    var keyboardBelow = false

    /// Watch This Tab, from its menu: followed like an agent whatever runs in it (an agent xpnd doesn't know, a build).
    var watched = false
    /// What the tab's agent is doing, while it has one or is watched; nil for every other tab.
    fileprivate(set) var agentState: AgentWatch.State?
    /// When `agentState` began.
    fileprivate(set) var agentSince: ContinuousClock.Instant?
    /// The agent xpnd recognised ("claude"); nil for a tab that is only watched.
    fileprivate(set) var agentName: String?
    /// What the agent says it's working on: the title it set.
    fileprivate(set) var agentTopic: String?
    /// Behind `agentState`; unobserved, since it changes on every check while the agent works.
    @ObservationIgnored fileprivate var watch: AgentWatch?
    let color: ItemColor?
    let host: any TerminalHost
    fileprivate(set) var state = State.running
    /// "Sudo password copied", shown over the terminal until `until` or until the clipboard no longer holds it.
    var copiedNotice: (text: String, until: Date)?
    /// A password to send into this tab, shown over the terminal.
    var passwordOffer: PasswordOffer?
    enum UploadNotice: Equatable { case running(String), done(String), failed(String) }
    /// An upload's progress or outcome, at the bottom of the terminal.
    var uploadNotice: UploadNotice?
    var uploadTask: Task<Void, Never>?
    /// Images pasted or dropped into this tab or its shell below, oldest first, for the previews over its terminal.
    var pastedImages: [PastedImage] = []

    /// The last `maxPastedImages` are kept: each holds a thumbnail of up to 768 px, about 1.5 MB.
    func addPastedImage(_ url: URL) {
        pastedImages = (pastedImages + [PastedImage(url: url)]).suffix(Self.maxPastedImages)
    }

    static let maxPastedImages = 30
    /// Where the last upload went, for the next one to start from.
    var lastUploadFolder = "~"
    /// This tab's Files drawer, made when it is first shown.
    var files: FilesDrawerModel?
    /// The socket `files` was made for: a shell tab's next ssh run gets a new drawer.
    var filesSocket: String?
    /// The last save's outcome for a file opened from the drawer, at the bottom of the terminal.
    var editNotice: EditNotice?
    var filesShown = false
    /// The login whose drawer was opened on connect, so it opens once per login and a hide sticks until the next.
    var filesOpenedFor: String?
    /// The folder the drawer was last in, for the next one to start from.
    var lastFilesFolder: String?
    /// The past agent sessions of the folder this shell is in, newest first (`TerminalSessions.followPastSessions`).
    var pastSessions: [PastSession] = []
    /// The folder `pastSessions` is for; nil while the tab isn't a local shell at its prompt.
    var pastSessionsFolder: String?
    var pastSessionsShown = false
    /// When the panel last showed, so a key or click after it hides it.
    var pastSessionsShownAt: ContinuousClock.Instant?
    /// The read in progress, cancelled by the next.
    var pastSessionsLoad: Task<Void, Never>?

    var isLive: Bool { state == .running }
    /// A disconnected desktop is over but still holds its session and passwords until it's terminated.
    var needsTerminating: Bool {
        if case .ended = state { false } else { true }
    }

    init(connection: Connection?, name: String, kind: Kind, color: ItemColor?, host: any TerminalHost) {
        self.kind = kind
        connectionID = connection?.id
        self.name = name
        self.color = color
        self.host = host
    }
}

@MainActor @Observable final class TerminalSessions {
    private let makeHost: @MainActor (TabRequest) -> any TerminalHost
    private(set) var sessions: [TerminalSession] = []
    var selected: TerminalSession.ID?
    /// Where agents keep their sessions, and how one goes to the Trash; tests use their own.
    @ObservationIgnored var claudeRoot = ClaudeSessions.root
    @ObservationIgnored var antigravityRoot = AntigravitySessions.root
    @ObservationIgnored var isAntigravityOpen: @Sendable (URL, UUID) -> Bool = AntigravitySessions.isOpen
    @ObservationIgnored var trashItem: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// The live tabs closing the window or quitting asks about; a shell at its prompt goes quietly.
    var confirmCount: Int {
        sessions.filter { $0.isLive && ($0.host.needsCloseConfirmation || $0.below?.needsCloseConfirmation == true) }.count
    }
    /// Connections with a running session; one read per list lets SwiftUI track every session's state.
    var liveConnectionIDs: Set<Connection.ID> { Set(sessions.filter(\.isLive).compactMap(\.connectionID)) }
    /// The ones actually connected, for the sidebar's dot; a connecting tab is only live, so it can be cancelled.
    var establishedConnectionIDs: Set<Connection.ID> {
        Set(sessions.filter { $0.isLive && $0.host.isEstablished }.compactMap(\.connectionID))
    }

    /// The connection's running session (the selected tab if it qualifies), else any tab it still has.
    func session(for connectionID: Connection.ID) -> TerminalSession? {
        let mine = sessions.filter { $0.connectionID == connectionID }
        return mine.first { $0.isLive && $0.id == selected } ?? mine.first(where: \.isLive) ?? mine.first
    }

    init(makeHost: @escaping @MainActor (TabRequest) -> any TerminalHost) {
        self.makeHost = makeHost
    }

    /// Ended tabs a Reconnect asked to replace, by connection: that connection's next `open` takes the tab's place.
    private var replacements: [Connection.ID: TerminalSession.ID] = [:]

    /// `replacing`: an ended tab whose place the new one takes (else, the one `replaceOnNextOpen` named); a tab
    /// that isn't ended, or is gone, is left alone and the new one goes last.
    @discardableResult
    func open(_ request: TabRequest, for connection: Connection, color: ItemColor?,
              replacing: TerminalSession.ID? = nil) -> TerminalSession.ID {
        let session = TerminalSession(connection: connection, name: connection.name, kind: request.kind, color: color,
                                      host: makeHost(request))
        return add(session, replacing: replacing ?? replacements.removeValue(forKey: connection.id))
    }

    /// Runs `command` in the selected tab when it's a local shell at its prompt, and returns that tab; nil otherwise.
    func runInSelectedShell(_ command: SSHCommand, for connection: Connection.ID) -> TerminalSession.ID? {
        guard let session = selectedSession, session.connectionID == nil, session.kind == .terminal, session.isLive,
              session.host.run(session.host.sharing(command).shellLine, installsSocket: true) else { return nil }
        session.runConnectionID = connection
        session.ranConnections.insert(connection)
        return session.id
    }

    /// Whether closing `closing` leaves `connection` with no tab; a shell tab counts for every connection it ran.
    static func lastTab(of connection: Connection.ID, closing: TerminalSession.ID, in sessions: [TerminalSession]) -> Bool {
        sessions.filter { $0.connections.contains(connection) }.map(\.id) == [closing]
    }

    /// Shows each tab's drawer once when its login comes up (an ssh tab's, or a shell tab's next run), when Settings
    /// says so. Polled: a login coming up isn't observable.
    func openFilesOnLogin(_ settings: FilesSettings) {
        // `filesConnectionID`'s test, with the socket (a stat, and a process lookup in a shell tab) read once.
        for session in sessions where session.kind == .terminal && (session.connectionID ?? session.runConnectionID) != nil {
            guard let socket = session.host.uploadSocket, session.filesOpenedFor != socket else { continue }
            session.filesOpenedFor = socket
            if settings.enabled, settings.openOnConnect { session.filesShown = true }
        }
    }

    /// Each terminal tab's program, folder and agent, checked about once a second. `seen`: the tab the user is
    /// looking at. Returns the tabs whose agent has just begun to need a user who isn't looking.
    // shortcut: polled, so a title or a state lags by up to a second; upgrade if libghostty reports foreground changes and output
    @discardableResult
    func follow(seen: TerminalSession.ID?, now: ContinuousClock.Instant = .now) -> [TerminalSession.ID] {
        var needing: [TerminalSession.ID] = []
        for session in sessions where session.kind == .terminal {
            let live = session.isLive, host = session.host
            Self.set(\.program, live ? host.runningProgram : nil, on: session)
            if live, let folder = host.workingDirectory { Self.set(\.place, Self.folderName(URL(filePath: folder)), on: session) }
            // A shell at its prompt may still show the title of an agent whose ssh dropped.
            let titleCounts = session.connectionID != nil || session.program != nil
            let title = live && titleCounts ? host.terminalTitle : nil
            let agent = live ? AgentWatch.agent(program: session.program, title: title, titleCounts: titleCounts) : nil
            guard live, agent != nil || session.watched else {
                session.watch = nil
                Self.set(\.agentState, nil, on: session)
                Self.set(\.agentSince, nil, on: session)
                Self.set(\.agentName, nil, on: session)
                Self.set(\.agentTopic, nil, on: session)
                continue
            }
            var watch = session.watch ?? AgentWatch(now: now)
            let typing = host.lastInput.map { now - $0 < AgentWatch.typingGrace } ?? false
            if watch.check(host.screenSnapshot(), typing: typing, seen: session.id == seen, now: now) { needing.append(session.id) }
            session.watch = watch
            Self.set(\.agentState, watch.state, on: session)
            Self.set(\.agentSince, watch.since, on: session)
            Self.set(\.agentName, agent, on: session)
            Self.set(\.agentTopic, AgentWatch.topic(title: title), on: session)
        }
        return needing
    }

    /// An equal write would still redraw everything that reads the property.
    private static func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<TerminalSession, Value>, _ value: Value,
                                              on session: TerminalSession) {
        if session[keyPath: path] != value { session[keyPath: path] = value }
    }

    /// A folder as a tab shows it: its name, "~" for home.
    static func folderName(_ directory: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        return directory.standardizedFileURL == home ? "~" : directory.lastPathComponent
    }

    /// Whether a tab can have a shell below: a live terminal that is a shell on this Mac, or logged in to a server.
    func offersShellBelow(_ session: TerminalSession) -> Bool {
        session.kind == .terminal && session.isLive && (session.connectionID == nil || session.host.uploadSocket != nil)
    }

    /// ⌘J for the tab `id`. Shows its shell below (starting one first) and sends the keyboard there; with the
    /// keyboard already there, hides it and sends the keyboard back. Returns where the keyboard goes, true for
    /// below; nil when the tab can't have one.
    /// On a server it is a second shell over the tab's own login, which starts in the home folder; on this Mac it
    /// starts where the tab's shell, or the agent running in it, is.
    // shortcut: a server's shell starts in ~, since no command is sent with a path in it; type the cd there if that's wanted
    @discardableResult
    func toggleShellBelow(_ id: TerminalSession.ID, keyboardIsBelow: Bool) -> Bool? {
        guard let session = sessions.first(where: { $0.id == id }) else { return nil }
        if session.belowShown, keyboardIsBelow {
            session.belowShown = false
            session.keyboardBelow = false
            return false
        }
        if session.below == nil {
            guard offersShellBelow(session) else { return nil }
            let request: TabRequest = if let socket = session.host.uploadSocket {
                .serverShell(socket: socket)
            } else {
                .local(directory: GhosttyTerminalHost.startDirectory(
                    session.host.workingDirectory, home: FileManager.default.homeDirectoryForCurrentUser))
            }
            let host = makeHost(request)
            host.onImage = { [weak session] in session?.addPastedImage($0) }
            // Its own `exit`, or the server's end of it, closes the pane.
            host.onExit = { [weak self, weak session] _ in
                guard let self, let session else { return }
                dropShellBelow(session)
                if selected == session.id { focusSelected() }
            }
            session.below = host
        }
        session.belowShown = true
        session.keyboardBelow = true
        return true
    }

    private func dropShellBelow(_ session: TerminalSession) {
        session.below?.terminate()
        session.below = nil
        session.belowShown = false
        session.keyboardBelow = false
    }

    /// How long after a key xpnd waits before it changes tabs by itself.
    static let typingPause: Duration = .seconds(5)

    /// The tab to go to unasked (Settings → Agents): the agent that has waited longest. None while the
    /// user typed within `typingPause`, so a command is never cut off, or while the selected tab's own agent waits,
    /// so tabs don't take turns.
    func tabToSwitchTo(lastTyped: ContinuousClock.Instant?, now: ContinuousClock.Instant = .now) -> TerminalSession.ID? {
        if let lastTyped, now - lastTyped < Self.typingPause { return nil }
        let waiting = sessions.filter { $0.agentState == .needsYou }
        guard !waiting.contains(where: { $0.id == selected }) else { return nil }
        return waiting.min { ($0.agentSince ?? now) < ($1.agentSince ?? now) }?.id
    }

    /// The tabs with an agent (or watched), in tab order.
    var agentTabs: [TerminalSession] { sessions.filter { $0.agentState != nil } }

    /// A live socket for `connection`: `last` while a tab of it still has that one, else the preferred tab's when it
    /// matches, else any tab's.
    func fileSocket(for connection: Connection.ID, over last: String? = nil, preferring: TerminalSession.ID?) -> String? {
        let mine = sessions.filter { $0.filesConnectionID == connection }
        if let last, mine.contains(where: { $0.host.uploadSocket == last }) { return last }
        return (mine.first { $0.id == preferring } ?? mine.first)?.host.uploadSocket
    }

    /// A local shell in `directory`, named for the folder ("~" for home), after the other tabs.
    @discardableResult
    func openLocal(_ directory: URL) -> TerminalSession.ID {
        let session = TerminalSession(connection: nil, name: Self.folderName(directory), kind: .terminal, color: nil, host: makeHost(.local(directory: directory)))
        return add(session, replacing: nil)
    }

    private func add(_ session: TerminalSession, replacing old: TerminalSession.ID?) -> TerminalSession.ID {
        let id = session.id
        session.host.onExit = { [weak self] status in self?.ended(id, status) }
        session.host.onDisconnect = { [weak self] reason in self?.disconnected(id, reason) }
        session.host.onReconnecting = { [weak self] in self?.reconnecting(id) }
        session.host.onDropFiles = { [weak self] urls in self?.upload(urls, to: id) }
        session.host.onImage = { [weak session] in session?.addPastedImage($0) }
        if let index = sessions.firstIndex(where: { $0.id == old }), case .ended = sessions[index].state {
            sessions[index] = session // an ended host has nothing left to terminate
        } else {
            sessions.append(session)
        }
        selected = id
        return id
    }

    /// The ended tab `id`'s Reconnect: the connect that follows opens in its place.
    func replaceOnNextOpen(_ id: TerminalSession.ID) {
        guard let session = sessions.first(where: { $0.id == id }), case .ended = session.state,
              let connectionID = session.connectionID else { return }
        replacements[connectionID] = id
    }

    /// The bar under an ended tab. ssh exits 255 when it couldn't connect, and has printed why above.
    static func endedText(_ status: Int32?) -> String {
        switch status {
        case 255?: "ssh couldn't connect (see the message above)"
        case let status?: "Session ended (exit \(status))"
        case nil: "Session ended (signal)"
        }
    }

    /// Over the tab `id` (the one the connect opened), for as long as the clipboard keeps the password. Another tab of
    /// the same connection may sit at a shell prompt, where a paste would run the password and keep it in the history.
    /// With no tab (an external terminal's connect) it only takes the other banners down.
    func showCopied(_ text: String, in id: TerminalSession.ID?) {
        // The clipboard holds one secret: an older tab's banner would offer this one as its own.
        for other in sessions where other.id != id { other.copiedNotice = nil }
        guard let session = sessions.first(where: { $0.id == id }), session.isLive else { return }
        let until = Date.now + TimeInterval(SecretClipboard.clearAfter.components.seconds)
        session.copiedNotice = (text, until)
        // Gone with the countdown, or its timeline would keep reading the pasteboard every second.
        Task { [weak session] in
            try? await Task.sleep(for: SecretClipboard.clearAfter)
            if let session, session.copiedNotice?.until == until { session.copiedNotice = nil }
        }
    }

    /// Offers `password` over the tab `id` and returns whether it went in: the tab the connect opened, since a
    /// connection can have several. Automatic offers send as soon as a password prompt shows, for `automaticWindow`,
    /// then wait for a click; either kind ends after `PasswordOffer.lifetime`, or with its tab.
    func offer(_ label: String, password: String, in id: TerminalSession.ID, automatic: Bool, onlyFor: String? = nil,
               automaticWindow: Duration = PasswordOffer.automaticWindow) async -> Bool {
        guard let session = sessions.first(where: { $0.id == id }), session.isLive else { return false }
        session.passwordOffer?.finish(sent: false)
        let offer = PasswordOffer(label: label, password: password, automatic: automatic, onlyFor: onlyFor)
        session.passwordOffer = offer
        // shortcut: polls the screen 4×/s while an offer is open; upgrade to a libghostty output callback if one appears and this shows in profiles
        let start = ContinuousClock.now // the window runs from the offer, however late the watch first runs
        let watch = Task { @MainActor [weak session] in
            while ContinuousClock.now < start + PasswordOffer.lifetime, !offer.isFinished, let session, session.isLive {
                if offer.automatic {
                    if ContinuousClock.now < start + automaticWindow { offer.send(through: session.host, byItself: true) } else { offer.automatic = false }
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            offer.finish(sent: false)
        }
        let sent = await withTaskCancellationHandler {
            await offer.result()
        } onCancel: {
            Task { @MainActor in offer.finish(sent: false) }
        }
        watch.cancel()
        if session.passwordOffer === offer { session.passwordOffer = nil }
        return sent
    }

    func close(_ id: TerminalSession.ID) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        if session.needsTerminating { session.host.terminate() }
        dropShellBelow(session)
        remove(id)
    }

    /// A disconnected tab only; it shows as running until the host reports again.
    func reconnect(_ id: TerminalSession.ID) {
        guard let session = sessions.first(where: { $0.id == id }), case .disconnected = session.state else { return }
        session.state = .running
        session.host.reconnect() // may report a failure before it returns
    }

    func terminateAll() {
        for session in sessions {
            session.passwordOffer?.finish(sent: false)
            if session.needsTerminating { session.host.terminate() }
            dropShellBelow(session)
        }
        sessions = []
        selected = nil
    }

    static func terminateQuestion(count: Int) -> String {
        "Terminate \(EditorRules.count(count, "session"))?"
    }

    private func ended(_ id: TerminalSession.ID, _ status: Int32?) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        dropShellBelow(session) // it was this terminal's companion
        if status == 0 { remove(id) } else { session.state = .ended(status) }
    }

    private func disconnected(_ id: TerminalSession.ID, _ reason: String?) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        if let reason { session.state = .disconnected(reason) } else { remove(id) }
    }

    private func reconnecting(_ id: TerminalSession.ID) {
        guard let session = sessions.first(where: { $0.id == id }), case .disconnected = session.state else { return }
        session.state = .running
    }

    /// A tab dropped on another takes its place, and the ones between shift toward where it came from.
    func move(_ id: TerminalSession.ID, onto target: TerminalSession.ID) {
        guard id != target, let from = sessions.firstIndex(where: { $0.id == id }),
              let to = sessions.firstIndex(where: { $0.id == target }) else { return }
        sessions.insert(sessions.remove(at: from), at: to)
    }

    /// One step past its neighbour in `tabs` (a sidebar section shows only some), for keyboard and VoiceOver users.
    func move(_ id: TerminalSession.ID, by step: Int, among tabs: [TerminalSession]? = nil) {
        let tabs = tabs ?? sessions
        guard let index = tabs.firstIndex(where: { $0.id == id }), tabs.indices.contains(index + step) else { return }
        move(id, onto: tabs[index + step].id)
    }

    /// Removes a tab; if it was selected, the tab after it (else before it) takes over.
    private func remove(_ id: TerminalSession.ID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        // A tab that is gone takes no password: the offer would keep it, and keep trying, for a minute.
        sessions[index].passwordOffer?.finish(sent: false)
        sessions.remove(at: index)
        guard selected == id else { return }
        selected = sessions.indices.contains(index) ? sessions[index].id : sessions.last?.id
    }
}
