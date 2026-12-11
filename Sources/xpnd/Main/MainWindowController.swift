import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class MainWindowModel {
    var selection: SidebarItem?
    /// A field the sidebar asks the Details editor to focus.
    var focus: EditorFocus?
    /// The Details editor, as a card over the terminal while sessions are open.
    var editorShown = false
    /// Edit → Find puts the keyboard in the sidebar's search field.
    var searching = false
    /// The column's toggle (View → Hide Sidebar, the tab bar's button) in Always Shown mode; remembered across launches.
    var sidebarShown: Bool { didSet { defaults.set(sidebarShown, forKey: "sidebarShown") } }
    /// The sidebar floating over the terminal in mouse-over mode, by hover or the toggle; never remembered.
    var overlayShown = false
    /// Folders open in the sidebar, by the id connections.yaml keeps; remembered across launches.
    var expandedFolders: Set<ConnectionFolder.ID> {
        didSet { defaults.set(expandedFolders.map(\.uuidString), forKey: "expandedFolders") }
    }
    /// Snippet groups open in the sidebar, by name: a group gets a new id on every load. Remembered across launches.
    var expandedGroups: Set<String> { didSet { defaults.set(Array(expandedGroups), forKey: "expandedGroups") } }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        sidebarShown = defaults.object(forKey: "sidebarShown") as? Bool ?? true
        expandedFolders = Set((defaults.stringArray(forKey: "expandedFolders") ?? []).compactMap(UUID.init(uuidString:)))
        expandedGroups = Set(defaults.stringArray(forKey: "expandedGroups") ?? [])
    }

    /// Keeps a renamed group open. Ids hold within a launch, so a group in both lists with a new name was renamed.
    /// shortcut: groups sharing a name share their open state, until group names must be unique.
    func followGroupRenames(from old: [SnippetGroup], to new: [SnippetGroup]) {
        let names = Dictionary(new.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        for group in old where expandedGroups.contains(group.name) {
            guard let name = names[group.id], name != group.name else { continue }
            expandedGroups.remove(group.name)
            expandedGroups.insert(name)
        }
    }

    /// With no tabs the sidebar always shows as a column: the Details beside it would otherwise be a dead end.
    func sidebarColumnShown(hasTabs: Bool, mode: SidebarMode) -> Bool {
        !hasTabs || (mode == .always && sidebarShown)
    }

    /// The toggle: the column in Always Shown mode, the overlay in mouse-over mode.
    func toggleSidebar(hasTabs: Bool, mode: SidebarMode) {
        if hasTabs && mode == .hover { overlayShown.toggle() } else { sidebarShown.toggle() }
    }

    /// What the toggle would hide, for its title.
    func sidebarShowing(hasTabs: Bool, mode: SidebarMode) -> Bool {
        hasTabs && mode == .hover ? overlayShown : sidebarColumnShown(hasTabs: hasTabs, mode: mode)
    }

    /// Clears the selection too, so a click on the same sidebar row opens the card again.
    func hideEditor() {
        editorShown = false
        selection = nil
    }
}

/// The main window: connections and snippets in the sidebar, the selection's Details on the right.
/// xpnd has a Dock icon only while it's open.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    private let model: MainWindowModel
    let sessions: TerminalSessions
    private let fileSessions: FileSessions
    /// Files opened from the drawer, app-wide: each save goes back over a live tab of the connection it came from.
    let remoteEditing: RemoteEditing
    private let cancelPasswordPhase: () -> Void
    private let connectionEditing: ConnectionEditing
    private let snippetEditing: SnippetEditing
    private let agentNotifier = AgentNotifier()
    /// When a key was last pressed anywhere in xpnd: the time only, never the key.
    private var lastTyped: ContinuousClock.Instant?

    init(store: SnippetStore, connections: ConnectionStore, provider: @escaping @MainActor () -> any CredentialProvider,
         preferredAccount: @escaping @MainActor () -> String?, keysDirectory: URL,
         connect: @escaping (Connection.ID, _ sudo: Bool) -> Void, duplicate: @escaping (Connection.ID?) -> Void,
         cancelPasswordPhase: @escaping () -> Void, openSettings: @escaping () -> Void,
         sudoPassword: @escaping @MainActor (Connection.ID) async -> String?) {
        let model = MainWindowModel()
        self.model = model
        weak var presenter: NSWindow? // set below, once the window exists
        let sessions = TerminalSessions { request in
            switch request {
            case .terminal(let command):
                GhosttyTerminalHost(command: command)
            case .local(let directory):
                GhosttyTerminalHost(directory: directory)
            case .serverShell(let socket):
                GhosttyTerminalHost(command: SSHCommand(arguments: ["ssh"] + SSHUpload.shellArguments(socket: socket)), sharesLogin: false)
            case .remoteDesktop(let config, let password, let gatewayPassword):
                RDPHost(config: config, password: password, gatewayPassword: gatewayPassword, presentIn: { presenter })
            }
        }
        self.sessions = sessions
        self.cancelPasswordPhase = cancelPasswordPhase
        let fileSessions = FileSessions(sudoPassword: sudoPassword)
        self.fileSessions = fileSessions
        weak var edits: RemoteEditing? // set below, for notify
        let remoteEditing = RemoteEditing(
            files: { id, asRoot throws(SFTPError) in
                guard let socket = sessions.fileSocket(for: id, preferring: sessions.selected) else { throw .closed("not connected") }
                return try await fileSessions.client(socket: socket, asRoot: asRoot, connectionID: id)
            },
            confirmOverwrite: { file in
                let alert = NSAlert()
                alert.messageText = "“\((file.remotePath as NSString).lastPathComponent)” changed on \(file.connectionName)"
                alert.informativeText = "It changed on the server after you opened it. Overwrite it with your copy, or keep yours on this Mac without uploading?"
                alert.addButton(withTitle: "Overwrite")
                alert.addButton(withTitle: "Keep Mine")
                if await ask(alert, in: presenter) == .alertFirstButtonReturn { return true }
                NSWorkspace.shared.activateFileViewerSelecting([file.localURL])
                return false
            },
            notify: { id, notice in
                switch notice {
                case .waiting(_, let file), .failed(_, let file, _):
                    guard edits?.edited[file] != nil else { return } // discarded meanwhile: a Retry would do nothing
                case .saved: break
                }
                let socket = sessions.fileSocket(for: id, preferring: sessions.selected)
                let tab = socket.flatMap { socket in sessions.sessions.first { $0.host.uploadSocket == socket } } ?? sessions.selectedSession
                tab?.editNotice = notice
            },
            openApp: Self.open)
        edits = remoteEditing
        self.remoteEditing = remoteEditing
        let editing = ConnectionEditing(
            store: connections, snippets: store, provider: provider, preferredAccount: preferredAccount,
            keysDirectory: keysDirectory, connect: connect,
            disconnect: { id in
                guard let session = sessions.session(for: id), session.isLive else { return }
                confirmClose(session, in: sessions, editing: remoteEditing, window: NSApp.keyWindow)
            },
            showSession: { id in
                guard let session = sessions.session(for: id) else { return }
                sessions.selected = session.id
                model.hideEditor()
                sessions.focusSelected()
            })
        let snippetEditing = SnippetEditing(store: store, connections: connections)
        connectionEditing = editing
        self.snippetEditing = snippetEditing
        let host = NSHostingController(rootView: MainView(
            model: model, connections: editing, editing: snippetEditing, sessions: sessions,
            duplicate: duplicate, openSettings: openSettings, fileSessions: fileSessions, remoteEditing: remoteEditing))
        // The SwiftUI minimum becomes the window's; the user sizes it from there.
        host.sizingOptions = [.minSize]
        let window = NSWindow(contentViewController: host)
        window.title = "xpnd"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 1000, height: 640))
        window.isReleasedWhenClosed = false
        presenter = window
        super.init(window: window)
        window.delegate = self
        followTabs()
        agentNotifier.showTab = { [weak self] in self?.showTab($0) }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.lastTyped = .now }
            return event
        }
        Task { @MainActor [weak self] in
            while self != nil, !Task.isCancelled {
                self?.followAgents()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// The last agent sound, held so it plays to the end.
    private var agentSound: NSSound?

    /// Each second: every tab's program, folder and agent (`TerminalSessions.follow`), its folder's past sessions, what Settings → Agents does
    /// when one starts working or begins to need the user, and the Files drawer of a login that just came up.
    private func followAgents() {
        // Looking at a tab means xpnd in front, this window key, and no editor card over the terminal.
        let looking = NSApp.isActive && window?.isKeyWindow == true && !model.editorShown
        let before = Dictionary(uniqueKeysWithValues: sessions.sessions.map { ($0.id, $0.agentState) })
        let needing = sessions.follow(seen: looking ? sessions.selected : nil)
        let settings = AppSettings.shared
        sessions.followPastSessions(mode: settings.pastSessions)
        // One sound a second at most, whatever number of tabs changed; stopping is the one that wants the user.
        let changes = Set(sessions.sessions.compactMap { AgentWatch.change(from: before[$0.id] ?? nil, to: $0.agentState) })
        if let change = changes.contains(.stopped) ? AgentWatch.Change.stopped : changes.first {
            agentSound = (change == .stopped ? settings.agentStoppedSound : settings.agentStartedSound).sound
            agentSound?.play()
        }
        // Never under a card or a sheet: the tab's terminal would take the keyboard from it.
        if settings.agentSwitchesTab, !model.editorShown, window?.attachedSheet == nil,
           let id = sessions.tabToSwitchTo(lastTyped: lastTyped) {
            sessions.selected = id
        }
        if settings.agentNotifications {
            // One the switch just put in front of the user needs no banner.
            for tab in sessions.sessions where needing.contains(tab.id) && !(looking && tab.id == sessions.selected) {
                agentNotifier.post(for: tab.id, agent: tab.agentName, title: tab.title, topic: tab.agentTopic,
                                   sound: settings.agentStoppedSound == .none)
            }
        }
        // Where the keyboard is in the tab being looked at, so coming back to the tab puts it there again.
        if looking, let tab = sessions.selectedSession, let below = tab.below, let responder = window?.firstResponder as? NSView {
            let isBelow = tab.belowShown && responder.isDescendant(of: below.view)
            if tab.keyboardBelow != isBelow { tab.keyboardBelow = isBelow }
        }
        agentNotifier.withdraw(keeping: Set(sessions.sessions.filter { $0.agentState == .needsYou }.map(\.id)))
        // A login coming up isn't observable, so the Files drawer's open-on-connect rides this tick.
        sessions.openFilesOnLogin(settings.files)
    }

    /// Goes to a tab, over any editor card, and gives it the keyboard.
    func showTab(_ id: TerminalSession.ID) {
        guard sessions.sessions.contains(where: { $0.id == id }) else { return }
        sessions.selected = id
        model.hideEditor()
        show(selecting: nil)
        sessions.focusSelected()
    }

    /// A downloaded copy in `bundleID`'s app (`FilesSettings.openingApp`); never the file type's default, which could run it.
    private static func open(_ url: URL, with bundleID: String?) {
        let workspace = NSWorkspace.shared
        guard let app = AppSettings.shared.files.openingApp(
            chosen: bundleID, installed: workspace.urlForApplication(withBundleIdentifier:),
            plainText: workspace.urlForApplication(toOpen: .plainText)) else {
            let alert = NSAlert()
            alert.messageText = "No app to open “\(url.lastPathComponent)” with"
            alert.informativeText = "Choose an editor in Settings → Files."
            alert.runModal()
            return
        }
        workspace.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    /// On every change of tabs: closes the file sessions of logins that ended, and deletes a connection's copies once
    /// no open tab has it (or has run it) and every edit reached the server.
    private func followTabs() {
        let referenced = withObservationTracking {
            Set(sessions.sessions.flatMap(\.connections))
        } onChange: { [weak self] in
            Task { @MainActor in self?.followTabs() }
        }
        fileSessions.prune(liveSockets: Set(sessions.sessions.compactMap(\.host.uploadSocket)))
        for id in Set(remoteEditing.edited.values.map(\.connectionID)).subtracting(referenced) where !remoteEditing.hasUnsent(id) {
            remoteEditing.discard(id)
        }
    }

    /// The servers with edits that haven't reached them, for the quit question; `withTabs`, only those of connections
    /// with a tab, for closing the window.
    func unsentServers(withTabs: Bool = false) -> [String] {
        let tabs = Set(sessions.sessions.flatMap(\.connections))
        return Dictionary(grouping: remoteEditing.edited.values, by: \.connectionID)
            .compactMap { id, copies in (!withTabs || tabs.contains(id)) && remoteEditing.hasUnsent(id) ? copies.first?.connectionName : nil }
            .sorted()
    }

    /// The selected tab, while View → Show/Hide Shell Below applies to it.
    var shellBelowTab: TerminalSession? {
        guard window?.isVisible == true, let tab = sessions.selectedSession, tab.below != nil || sessions.offersShellBelow(tab) else { return nil }
        return tab
    }

    /// The selected tab, while View → Show/Hide Files applies to it.
    var filesTab: TerminalSession? {
        guard window?.isVisible == true, let tab = sessions.selectedSession, tab.offersFiles else { return nil }
        return tab
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// nil keeps the current selection.
    func show(selecting item: SidebarItem?) {
        if let item { model.selection = item }
        NSApp.setActivationPolicy(.regular)
        window?.showFromMenuBar()
    }

    /// Opens a session's tab over any editor card, and shows the window.
    /// An ssh connection runs in the selected local shell when it's at its prompt, `mayReuseShell` (a pick) and Settings
    /// say so (Open connections in a new tab off); else a new tab.
    func openTab(_ request: TabRequest, for connection: Connection, color: ItemColor?, mayReuseShell: Bool = false) -> TerminalSession.ID {
        model.hideEditor()
        show(selecting: nil)
        if mayReuseShell, case .terminal(let command) = request, !AppSettings.shared.builtInTerminal.connectsInNewTab,
           let id = sessions.runInSelectedShell(command, for: connection.id) {
            sessions.focusSelected()
            return id
        }
        return sessions.open(request, for: connection, color: color)
    }

    func toggleSidebar() { model.toggleSidebar(hasTabs: !sessions.sessions.isEmpty, mode: AppSettings.shared.sidebarMode) }
    var sidebarShown: Bool { model.sidebarShowing(hasTabs: !sessions.sessions.isEmpty, mode: AppSettings.shared.sidebarMode) }

    /// A local shell, over any editor card: in the folder the selected shell tab is in, as other terminals' new
    /// tabs are, else the one Settings names (home if it's gone).
    func openLocalTab() {
        model.hideEditor()
        show(selecting: nil)
        let home = FileManager.default.homeDirectoryForCurrentUser
        let start = sessions.selectedSession?.host.workingDirectory ?? AppSettings.shared.builtInTerminal.startDirectory
        sessions.openLocal(GhosttyTerminalHost.startDirectory(start, home: home))
    }

    // The File and Edit menus. On failure the save message shows in the Details of what's selected.

    /// Into the selected group (or the selected snippet's), else the first; a group is made if there is none.
    func newSnippet(text: String = "") {
        guard let target = EditorRules.snippetTarget(for: model.selection, in: snippetEditing.store.library) ?? snippetEditing.addGroup(),
              let group = snippetEditing.group(target),
              let id = snippetEditing.addSnippet(to: group, connections: connectionEditing.library, text: text) else { return }
        model.selection = .snippet(id)
    }

    func newSnippetGroup() {
        guard let id = snippetEditing.addGroup() else { return }
        model.selection = .snippetGroup(id)
        model.focus = .name
    }

    /// Into the selected folder (or the selected connection's), else the first; a folder is made if there is none.
    func newConnection() {
        let library = connectionEditing.library
        guard let folder = EditorRules.addTarget(for: model.selection, in: library) ?? library.folders.first?.id
                ?? connectionEditing.addFolder(in: nil),
              let id = connectionEditing.addConnection(in: folder) else { return }
        model.selection = .connection(id)
        model.focus = .name
    }

    func find() {
        model.searching = true
    }

    /// Whether xpnd's menus take ⌘N, ⌘F, ⌘M and ⌘H: not in a desktop tab, where they went to Windows before.
    nonisolated static func menuTakesKeys(focusedSessionKind: TerminalSession.Kind?) -> Bool {
        focusedSessionKind != .remoteDesktop
    }

    /// Whether the keyboard is in a session's terminal or desktop.
    var terminalHasFocus: Bool { focusedSessionKind != nil }

    /// The kind of the session whose view holds the first responder. Requires the main window to be key: a window
    /// keeps its first responder after the app deactivates or another window (Settings, a panel) takes key.
    var focusedSessionKind: TerminalSession.Kind? {
        guard let window, window.isKeyWindow, let responder = window.firstResponder as? NSView else { return nil }
        return sessions.sessions.first {
            responder.isDescendant(of: $0.host.view) || $0.below.map { responder.isDescendant(of: $0.view) } == true
        }?.kind
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let servers = unsentServers(withTabs: true)
        if !servers.isEmpty {
            confirmUnsentEdits(on: servers, in: sender) { [weak self] in
                self?.sessions.terminateAll()
                self?.cancelPasswordPhase()
                sender.close()
            }
            return false
        }
        guard sessions.confirmCount > 0 else {
            sessions.terminateAll() // idle shells end with the window, unasked
            return true
        }
        confirmTerminate(count: sessions.confirmCount, in: sender) { [weak self] in
            self?.sessions.terminateAll()
            self?.cancelPasswordPhase()
            sender.close()
        }
        return false
    }

    /// Back to menu-bar only; xpnd keeps running.
    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}

private struct MainView: View {
    @Bindable var model: MainWindowModel
    let connections: ConnectionEditing
    let editing: SnippetEditing
    let sessions: TerminalSessions
    let duplicate: (Connection.ID?) -> Void
    let openSettings: () -> Void
    let fileSessions: FileSessions
    let remoteEditing: RemoteEditing
    /// A reload from disk gives snippets new ids, so the selected group or snippet is found again by
    /// its name or keyword.
    @State private var selectedName: String?
    /// Connections keep their ids, but a hand edit can drop them: then the folder names from the
    /// root (and the connection's name) find the item again.
    @State private var selectedPath: [String]?
    /// An item with something to lose, waiting for its delete to be confirmed.
    @State private var deleting: SidebarItem?
    @Environment(\.undoManager) private var undoManager

    private var sidebar: some View {
        Sidebar(connections: connections, editing: editing, sessions: sessions, selection: $model.selection, focus: $model.focus,
                searchPresented: $model.searching, expandedFolders: $model.expandedFolders, expandedGroups: $model.expandedGroups,
                openSettings: openSettings, delete: askDelete, showTab: showTab, duplicate: duplicate, closeTab: closeTab)
    }

    /// The sidebar's Terminals list closes a tab as the tab bar does.
    private func closeTab(_ session: TerminalSession) {
        confirmClose(session, in: sessions, editing: remoteEditing, window: session.host.view.window)
    }

    /// The Agents list's click: the tab, over any editor card, with the keyboard.
    private func showTab(_ id: TerminalSession.ID) {
        sessions.selected = id
        model.hideEditor()
        sessions.focusSelected()
    }

    /// The same sidebar over the terminal, with its own search field (a `.sidebar` search needs a split view column).
    private var floatingSidebar: some View {
        Sidebar(connections: connections, editing: editing, sessions: sessions, selection: $model.selection, focus: $model.focus,
                searchPresented: $model.searching, expandedFolders: $model.expandedFolders, expandedGroups: $model.expandedGroups,
                openSettings: openSettings, delete: askDelete, showTab: showTab, duplicate: duplicate, closeTab: closeTab, floating: true)
    }

    var body: some View {
        let question = deleting.flatMap { EditorRules.deleteQuestion(for: $0, connections: connections.library, snippets: editing.store.library) }
        let mode = AppSettings.shared.sidebarMode
        let hasTabs = !sessions.sessions.isEmpty
        NavigationSplitView(columnVisibility: Binding(
            get: { model.sidebarColumnShown(hasTabs: hasTabs, mode: mode) ? .all : .detailOnly },
            set: { if mode == .always { model.sidebarShown = $0 != .detailOnly } })) {
            sidebar.navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            Group {
                // With no tabs, a selection shows its Details; with none, the tab bar's + over the start page.
                if !hasTabs, model.selection != nil {
                    details
                } else {
                    TerminalWorkspace(sessions: sessions, duplicate: duplicate, settings: AppSettings.shared.builtInTerminal,
                                      saveDisplay: connections.saveDisplay,
                                      sidebarShown: model.sidebarShowing(hasTabs: true, mode: mode),
                                      toggleSidebar: { model.toggleSidebar(hasTabs: true, mode: mode) },
                                      edgeOverlay: hasTabs ? edgeOverlay(mode) : nil, fileSessions: fileSessions, editing: remoteEditing,
                                      connectionName: { connections.library.connection($0)?.name ?? "the server" },
                                      placeholder: AnyView(StartPage(library: connections.library, recents: AppSettings.shared.recentConnections,
                                                                     newTerminal: { duplicate(nil) }, connect: { connections.connect($0, false) })))
                        .overlay { if model.editorShown { editorCard } }
                }
            }
            .navigationSplitViewColumnWidth(min: 480, ideal: 700)
        }
        .frame(minWidth: 900, minHeight: 560)
        .confirmationDialog(question?.title ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { item in
            Button("Delete", role: .destructive) { delete(item) }
        } message: { _ in
            Text(question?.message ?? "")
        }
        .onChange(of: model.selection) { if !sessions.sessions.isEmpty && model.selection != nil { model.editorShown = true } }
        // Back to the selected item's Details with the last tab gone; the next first tab shows its terminal.
        .onChange(of: sessions.sessions.isEmpty) { model.editorShown = false }
        // A code-driven selection (the quick menu) opens the card while the terminal still has the keyboard.
        .onChange(of: model.editorShown) { if model.editorShown { sessions.resignFocus() } }
        .onChange(of: editing.store.library) { old, new in
            model.followGroupRenames(from: old.groups, to: new.groups)
            reselect()
        }
        .onChange(of: connections.library) { reselectConnection() }
        .onChange(of: model.selection, initial: true) { remember() }
    }

    /// At the terminal's left edge: the sliding sidebar in mouse-over mode, else a tab that shows the hidden column.
    private func edgeOverlay(_ mode: SidebarMode) -> AnyView? {
        if mode == .hover { return AnyView(HoverSidebar(shown: $model.overlayShown) { floatingSidebar }) }
        return model.sidebarShown ? nil : AnyView(SidebarEdgeTab { model.toggleSidebar(hasTabs: true, mode: mode) })
    }

    private var details: some View {
        DetailsPane(connections: connections, editing: editing, sessions: sessions, selection: $model.selection, focus: $model.focus,
                    delete: askDelete)
    }

    /// The one way anything in the window is deleted. ⌘Z puts it back; a folder or group with things in it asks
    /// first too (`EditorRules.deleteQuestion`).
    private func askDelete(_ item: SidebarItem) {
        let question = EditorRules.deleteQuestion(for: item, connections: connections.library, snippets: editing.store.library)
        if question == nil { delete(item) } else { deleting = item }
    }

    /// On failure the item is selected, so its Details shows why. A deleted snippet leaves its group selected.
    private func delete(_ item: SidebarItem) {
        var next: SidebarItem?
        let deleted: Bool
        switch item {
        case .folder, .connection:
            deleted = connections.delete(item, undo: undoManager)
        case .snippet(let id):
            next = editing.group(containing: id).map { .snippetGroup($0.id) }
            deleted = editing.snippet(id).map { editing.deleteSnippet($0, undo: undoManager) } ?? false
        case .snippetGroup(let id):
            deleted = editing.group(id).map { editing.deleteGroup($0, undo: undoManager) } ?? false
        }
        if !deleted { model.selection = item } else if model.selection == item { model.selection = next }
    }

    private var editorCard: some View {
        details
            .padding(.top, 28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .topTrailing) {
                Button("Close") {
                    model.hideEditor()
                    sessions.focusSelected()
                }
                .keyboardShortcut(.cancelAction)
                .padding(8)
            }
            .padding(24)
    }

    private func remember() {
        selectedName = switch model.selection {
        case .snippetGroup(let id): editing.group(id)?.name
        case .snippet(let id): editing.snippet(id)?.keyword
        default: nil
        }
        selectedPath = model.selection.flatMap(connections.library.namePath(of:))
    }

    private func reselectConnection() {
        let library = connections.library
        switch model.selection {
        case .folder(let id) where library.folder(id) == nil:
            model.selection = selectedPath.flatMap(library.folder(atNamePath:)).map { .folder($0.id) }
        case .connection(let id) where library.connection(id) == nil:
            model.selection = selectedPath.flatMap(library.connection(atNamePath:)).map { .connection($0.id) }
        default:
            break
        }
        remember()
    }

    private func reselect() {
        let groups = editing.store.library.groups
        switch model.selection {
        case .snippetGroup(let id) where editing.group(id) == nil:
            model.selection = groups.first { $0.name == selectedName }.map { .snippetGroup($0.id) }
        case .snippet(let id) where editing.snippet(id) == nil:
            model.selection = groups.lazy.flatMap(\.snippets).first { $0.keyword == selectedName }.map { .snippet($0.id) }
        default:
            break
        }
        // Follows in-app renames, so the next reload can still find them.
        remember()
    }
}

/// Pointing at the window's left edge, with the sidebar column hidden, slides out a tab that shows it again.
/// The hover zone widens to the tab while it shows, so moving onto the tab doesn't end the hover.
private struct SidebarEdgeTab: View {
    let show: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .leading) {
            Color.clear
            if hovering {
                Button(action: show) {
                    Image(systemName: "sidebar.left").frame(width: 24, height: 52)
                }
                .buttonStyle(.plain)
                .background(.regularMaterial, in: UnevenRoundedRectangle(bottomTrailingRadius: 8, topTrailingRadius: 8))
                .shadow(color: .black.opacity(0.25), radius: 3, x: 1)
                .help("Show Sidebar (⌃⌘S)")
                .accessibilityLabel("Show Sidebar")
                .transition(.move(edge: .leading))
            }
        }
        .frame(width: hovering ? 32 : 6)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { inside in withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { hovering = inside } }
    }
}

/// Mouse-over mode: a thin strip at the terminal's left edge that, after a pause, slides the sidebar out over the
/// terminal (no column, so the shell never reflows); it goes when the pointer leaves it. The pause keeps a text
/// selection started at the edge from opening it.
private struct HoverSidebar<Content: View>: View {
    @Binding var shown: Bool
    @ViewBuilder let content: () -> Content
    @State private var pending: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .leading) {
            Color.clear
                .frame(width: 6)
                .contentShape(Rectangle())
                .onHover { inside in
                    pending?.cancel()
                    guard inside else { return }
                    pending = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        if !Task.isCancelled { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { shown = true } }
                    }
                }
            if shown {
                content()
                    .frame(width: 260)
                    .frame(maxHeight: .infinity)
                    .background(.regularMaterial)
                    .overlay(alignment: .trailing) { Divider() }
                    .shadow(color: .black.opacity(0.25), radius: 12, x: 4)
                    .onHover { inside in if !inside { withAnimation(reduceMotion ? nil : .easeIn(duration: 0.15)) { shown = false } } }
                    .transition(.move(edge: .leading))
            }
        }
        .frame(maxHeight: .infinity, alignment: .leading)
    }
}
