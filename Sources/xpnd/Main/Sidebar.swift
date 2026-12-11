import SwiftUI

enum SidebarItem: Hashable {
    case folder(ConnectionFolder.ID), connection(Connection.ID), snippetGroup(SnippetGroup.ID), snippet(Snippet.ID)

    /// Plain text carried by a sidebar drag, so no custom type needs declaring; anything else dropped
    /// on the sidebar isn't one of these and is ignored.
    var dragText: String {
        switch self {
        case .folder(let id): "xpnd-sidebar:folder:\(id.uuidString)"
        case .connection(let id): "xpnd-sidebar:connection:\(id.uuidString)"
        case .snippetGroup(let id): "xpnd-sidebar:group:\(id.uuidString)"
        case .snippet(let id): "xpnd-sidebar:snippet:\(id.uuidString)"
        }
    }

    init?(dragText: String) {
        let parts = dragText.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3, parts[0] == "xpnd-sidebar", let id = UUID(uuidString: parts[2]) else { return nil }
        switch parts[1] {
        case "folder": self = .folder(id)
        case "connection": self = .connection(id)
        case "group": self = .snippetGroup(id)
        case "snippet": self = .snippet(id)
        default: return nil
        }
    }
}

/// The main window's sidebar: the connection tree, then snippet groups as one-level folders.
/// Double-clicking a connection (or Connect in its menu) connects; double-clicking a folder or group opens or closes it. Searching filters both: the
/// connections as a flat list, as the launcher shows them, and each group's snippets as the picker does.
/// Rows drag (`draggable`, carrying `SidebarItem.dragText`): between rows to reorder or move into
/// that list (`dropDestination` on the `ForEach`, which reports the index before the item is taken
/// out), onto a folder or group to move into it. Drops do nothing while searching, because the rows
/// shown aren't the stored order.
/// A section's heading is its first row, not the `Section`'s header: a header gets the system's show/hide toggle on
/// mouse-over, which pushed the "+" aside. Headings drag too, to put the sections in the user's order.
struct Sidebar: View {
    let connections: ConnectionEditing
    let editing: SnippetEditing
    let sessions: TerminalSessions
    @Binding var selection: SidebarItem?
    @Binding var focus: EditorFocus?
    /// True puts the keyboard in the search field (Edit → Find).
    @Binding var searchPresented: Bool
    /// Open folders, and groups opened by hand (by name); every group shows open while searching. Kept by the window's
    /// model, so both sidebars share them and they're remembered across launches.
    @Binding var expandedFolders: Set<ConnectionFolder.ID>
    @Binding var expandedGroups: Set<String>
    let openSettings: () -> Void
    /// Deletes an item, asking first when there is something to lose.
    let delete: (SidebarItem) -> Void
    /// Goes to a tab: the Agents list's click.
    var showTab: (TerminalSession.ID) -> Void = { _ in }
    /// A new tab: another local shell (nil), or the same connection again.
    var duplicate: (Connection.ID?) -> Void = { _ in }
    /// Closes a tab, asking first when something would be lost.
    var closeTab: (TerminalSession) -> Void = { _ in }
    /// Over the terminal (mouse-over mode): its search field is its own, not the split view's.
    var floating = false
    @State private var search = ""
    /// The group a drag is over (its "into" target), so it highlights.
    @State private var targetedGroup: SnippetGroup.ID?
    /// The heading a dragged heading is over.
    @State private var targetedSection: SidebarSection?
    @Environment(\.undoManager) private var undoManager

    private var searching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        if floating {
            VStack(spacing: 0) {
                TextField("Search", text: $search).textFieldStyle(.roundedBorder).padding(8)
                list
            }
        } else {
            list.searchable(text: $search, isPresented: $searchPresented, placement: .sidebar)
        }
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(AppSettings.shared.sidebarSections, id: \.self) { section in
                switch section {
                case .terminals: terminalsSection
                case .agents: agentsSection
                case .connections: connectionsSection
                case .snippets: snippetsSection
                }
            }
        }
        .contextMenu(forSelectionType: SidebarItem.self) { items in
            menu(for: items)
        } primaryAction: { items in
            switch items.count == 1 ? items.first : nil {
            case .connection(let id)?: connections.connect(id, NSEvent.modifierFlags.contains(.command))
            case .snippetGroup(let id)?: if let group = editing.group(id) { expandedGroups.formSymmetricDifference([group.name]) }
            case .folder(let id)?: expandedFolders.formSymmetricDifference([id])
            default: break
            }
        }
        // ⌫ with the list focused, as in Finder's sidebar and Mail.
        .onDeleteCommand {
            guard let selection else { return }
            let readOnly = switch selection {
            case .folder, .connection: connections.readOnly
            case .snippetGroup, .snippet: editing.readOnly
            }
            if !readOnly { delete(selection) }
        }
        // Whatever is selected is shown: a new connection lands in a closed (or until now empty) folder.
        .onChange(of: selection) { _, item in
            expandedFolders.formUnion(EditorRules.foldersToOpen(for: item, in: connections.library))
            if case .snippet(let id)? = item, let group = editing.group(containing: id) { expandedGroups.insert(group.name) }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("Version \(Self.version)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Settings", systemImage: "gearshape", action: openSettings)
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("Settings")
            }
            .padding(6)
        }
    }

    /// Every tab with an agent (or watched), on this Mac or a server: where it is, what it says it's working on, and
    /// its state. A click goes to the tab. Gone while searching, which is for connections and snippets.
    @ViewBuilder private var agentsSection: some View {
        if shows(.agents) {
            Section {
                heading(.agents) { EmptyView() }
                // With the tabs in the sidebar these rows are the agents' tabs, so they close and highlight as one.
                let asTabs = AppSettings.shared.tabsInSidebar
                let shown = sessions.agentTabs
                ForEach(shown) { tab in
                    TabRow(tab: tab, selected: asTabs && tab.id == sessions.selected, sessions: sessions, shown: shown,
                           show: { showTab(tab.id) }, close: asTabs ? { closeTab(tab) } : nil) { AgentRow(tab: tab) }
                        .contextMenu { TabMenu(session: tab, sessions: sessions, duplicate: duplicate) { closeTab(tab) } }
                }
            }
        }
    }

    /// The open tabs as a list, in place of the tab bar's chips (Settings → Terminal → Show tabs in the sidebar).
    /// A tab with an agent in it is under Agents instead, not in both.
    @ViewBuilder private var terminalsSection: some View {
        if shows(.terminals) {
            Section {
                heading(.terminals) {
                    Button("New Terminal Tab", systemImage: "plus") { duplicate(nil) }.help("New Terminal Tab (⌘T)")
                }
                let shown = sessions.sessions.filter { $0.agentState == nil }
                ForEach(shown) { tab in
                    TabRow(tab: tab, selected: tab.id == sessions.selected, sessions: sessions, shown: shown,
                           show: { showTab(tab.id) }, close: { closeTab(tab) }) {
                        HStack(spacing: 6) {
                            TabIcon(session: tab)
                            Text(tab.title).lineLimit(1)
                            if !tab.isLive { Text("ended").font(.caption).foregroundStyle(.secondary) }
                            Spacer(minLength: 4)
                        }
                    }
                    .contextMenu { TabMenu(session: tab, sessions: sessions, duplicate: duplicate) { closeTab(tab) } }
                }
            }
        }
    }

    /// Terminals and Agents show only with something in them, and not while searching, which is for connections
    /// and snippets.
    private func shows(_ section: SidebarSection) -> Bool {
        switch section {
        case .terminals: AppSettings.shared.tabsInSidebar && !searching && sessions.sessions.contains { $0.agentState == nil }
        case .agents: !sessions.agentTabs.isEmpty && !searching
        case .connections, .snippets: true
        }
    }

    private var connectionsSection: some View {
        let namespace = KeywordNamespace(snippets: editing.store.library, connections: connections.library)
        let established = sessions.establishedConnectionIDs
        return Section {
                heading(.connections) { addConnectionsMenu }
                if searching {
                    ForEach(ConnectionFilter.filter(ConnectionFilter.entries(connections.library), query: search), id: \.connection.id) { entry in
                        sidebarRow(EditorRules.displayName(entry.connection.name), detail: entry.pathText, symbol: ConnectionNode(connection: entry.connection, inherited: nil).symbol,
                                   color: entry.color, connected: established.contains(entry.connection.id))
                            .tag(SidebarItem.connection(entry.connection.id))
                    }
                } else {
                    if connections.library.folders.isEmpty, connections.store.loadError == nil {
                        emptyHint("Connections live in folders: add one with +, then a connection in it.")
                    }
                    ForEach(connections.library.folders) { folder in
                        FolderRows(folder: folder, namespace: namespace, drops: drops, inherited: nil, established: established, expanded: $expandedFolders)
                    }
                    .dropDestination(for: String.self) { texts, index in
                        for item in sidebarItems(texts) { drops.insert(item, nil, index, .folders) }
                    }
                }
            }
    }

    private var snippetsSection: some View {
        let library = editing.store.library
        return Section {
                heading(.snippets) {
                    Button("Add Snippet Group", systemImage: "plus") {
                        if let id = editing.addGroup() { selection = .snippetGroup(id) }
                    }
                    .help("Add Snippet Group")
                    .disabled(editing.readOnly)
                }
                if library.groups.isEmpty, !searching, editing.store.loadError == nil {
                    emptyHint("Snippets live in groups: add one with +, then a snippet in it.")
                }
                ForEach(library.groups) { group in
                    let shown = searching ? PickerFilter.filter(group.snippets, query: search) : group.snippets
                    if !searching || !shown.isEmpty {
                        snippetGroup(group, shown, expanded: Binding(
                            get: { searching || expandedGroups.contains(group.name) },
                            set: { if $0 { expandedGroups.insert(group.name) } else { expandedGroups.remove(group.name) } }))
                    }
                }
                .dropDestination(for: String.self) { texts, index in
                    for item in sidebarItems(texts) {
                        switch item {
                        case .snippetGroup(let id):
                            var probe = editing.store.library
                            guard !searching, probe.moveGroup(id, to: index), probe != editing.store.library else { continue }
                            _ = editing.moveGroup(id, to: index, undo: undoManager)
                        // A snippet dropped under a group's row goes into that group.
                        case .snippet(let id):
                            if let group = EditorRules.aboveTheLine(index: index, siblings: library.groups.map(\.id), container: nil) {
                                dropSnippet(id, into: group, at: nil)
                            }
                        default: break
                        }
                    }
                }
            }
    }

    private func emptyHint(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"

    /// A section's heading, with its "+" at the right: the section's first row. Dropping one heading on another
    /// puts its section there (the only place a heading's drag is taken); VoiceOver gets the same as two actions.
    private func heading<Control: View>(_ section: SidebarSection, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(section.title)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityAction(named: "Move Up") { move(section, by: -1) }
                .accessibilityAction(named: "Move Down") { move(section, by: 1) }
            Spacer()
            control().labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .font(.subheadline.weight(.semibold))
        .contentShape(Rectangle())
        .draggable(section)
        .dropDestination(for: SidebarSection.self) { dragged, _ in
            guard let dragged = dragged.first else { return false }
            AppSettings.shared.sidebarSections = SidebarSection.moving(dragged, onto: section, in: AppSettings.shared.sidebarSections)
            return true
        } isTargeted: { targetedSection = $0 ? section : targetedSection == section ? nil : targetedSection }
        .background(targetedSection == section ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }

    /// One step among the sections that show.
    private func move(_ section: SidebarSection, by step: Int) {
        let shown = AppSettings.shared.sidebarSections.filter(shows)
        guard let index = shown.firstIndex(of: section), shown.indices.contains(index + step) else { return }
        AppSettings.shared.sidebarSections = SidebarSection.moving(section, onto: shown[index + step], in: AppSettings.shared.sidebarSections)
    }

    /// Adds into the selected folder (or a selected connection's); a top-level folder is always offered.
    private var addConnectionsMenu: some View {
        let library = connections.library
        let target = EditorRules.addTarget(for: selection, in: library)
        return Menu("Add", systemImage: "plus") {
            if let target, let name = library.folder(target)?.name {
                Button("New Connection in “\(name)”") { select(connections.addConnection(in: target).map(SidebarItem.connection), focus: .name, else: .folder(target)) }
                Button("New Folder in “\(name)”") { select(connections.addFolder(in: target).map(SidebarItem.folder), focus: .name, else: .folder(target)) }
                Divider()
            }
            Button("New Top-Level Folder") { select(connections.addFolder(in: nil).map(SidebarItem.folder), focus: .name) }
        }
        // In a row a borderless menu's icon isn't given the text colour a button's is (a probe: black on the dark
        // sidebar under every menu and button style); the tint gives it one.
        .menuIndicator(.hidden).fixedSize().tint(.primary)
        .help("Add a connection or folder")
        .disabled(connections.readOnly)
    }

    /// What drops do; `FolderRows` gets the same so nested levels behave like the top one.
    private var drops: SidebarDrops {
        SidebarDrops(
            insert: { item, container, index, among in
                switch (item, among) {
                case (.connection, .connections), (.folder, .folders): drop(item, to: container, at: index)
                // A connection dropped under a folder's row goes into that folder.
                case (.connection, .folders):
                    let siblings = (container.flatMap(connections.library.folder) ?? nil)?.folders.map(\.id) ?? connections.library.folders.map(\.id)
                    if let target = EditorRules.aboveTheLine(index: index, siblings: siblings, container: container) { drop(item, to: target, at: nil) }
                // A folder dropped among a folder's connections goes into that folder.
                case (.folder, .connections): if let container { drop(item, to: container, at: nil) }
                default: break
                }
            },
            into: { item, folder in drop(item, to: folder, at: nil) })
    }

    /// Saves a move only if the model accepts it and it changes something: a refused drop (a folder
    /// into its own subtree, an item back onto its own folder) and a drop back where it started do
    /// nothing, instead of a red "changed" message or a rewrite that loses the file's comments.
    private func drop(_ item: SidebarItem, to container: ConnectionFolder.ID?, at index: Int?) {
        var probe = connections.library
        guard !searching, probe.move(item, to: container, at: index), probe != connections.library else { return }
        _ = connections.move(item, to: container, at: index, undo: undoManager)
    }

    private func dropSnippet(_ id: Snippet.ID, into group: SnippetGroup.ID, at index: Int?) {
        var probe = editing.store.library
        guard !searching, probe.moveSnippet(id, to: group, at: index), probe != editing.store.library else { return }
        _ = editing.moveSnippet(id, to: group, at: index, undo: undoManager)
    }

    private func snippetGroup(_ group: SnippetGroup, _ snippets: [Snippet], expanded: Binding<Bool>) -> some View {
        DisclosureGroup(isExpanded: expanded) {
            ForEach(snippets) { snippet in
                // Off by itself or with its group: either way it doesn't expand.
                let off = !snippet.enabled || !group.enabled
                sidebarRow(EditorRules.displayName(snippet.name), detail: snippet.keyword, symbol: "text.cursor")
                    .opacity(off ? 0.5 : 1)
                    .accessibilityValue(off ? "Off" : "")
                    .help(!snippet.enabled ? "Disabled: this snippet doesn't expand." : off ? "Its group is disabled, so it doesn't expand." : "")
                    .tag(SidebarItem.snippet(snippet.id))
                    .draggable(SidebarItem.snippet(snippet.id).dragText)
            }
            .dropDestination(for: String.self) { texts, index in
                for case .snippet(let id) in sidebarItems(texts) { dropSnippet(id, into: group.id, at: index) }
            }
        } label: {
            HStack {
                sidebarRow(EditorRules.displayName(group.name), detail: nil, symbol: "folder")
                    .foregroundStyle(group.enabled ? .primary : .secondary)
                Spacer()
                // Named for VoiceOver and the tooltip, which otherwise hear "New Snippet" and "Enabled" on every group.
                let name = EditorRules.displayName(group.name)
                Button("New Snippet in “\(name)”", systemImage: "plus") { addSnippet(to: group) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("New Snippet in “\(name)”")
                    .disabled(editing.readOnly)
                Toggle("“\(name)” enabled", isOn: editing.groupBinding(group, \.enabled))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    .disabled(editing.readOnly)
            }
            .help(group.enabled ? group.description : (["Disabled: its snippets don't expand."] + [group.description]).filter { !$0.isEmpty }.joined(separator: "\n"))
            .accessibilityValue(group.enabled ? "" : "Off")
            .tag(SidebarItem.snippetGroup(group.id))
            .draggable(SidebarItem.snippetGroup(group.id).dragText)
            .dropDestination(for: String.self) { texts, _ in
                for case .snippet(let id) in sidebarItems(texts) { dropSnippet(id, into: group.id, at: nil) }
                return true
            } isTargeted: { targetedGroup = $0 ? group.id : nil }
            .background(targetedGroup == group.id ? Color.accentColor.opacity(0.2) : .clear)
        }
    }

    @ViewBuilder private func menu(for items: Set<SidebarItem>) -> some View {
        let readOnly = connections.readOnly
        switch items.count == 1 ? items.first : nil {
        case .folder(let id)?:
            Group {
                Button("New Connection") { select(connections.addConnection(in: id).map(SidebarItem.connection), focus: .name, else: .folder(id)) }
                Button("New Folder") { select(connections.addFolder(in: id).map(SidebarItem.folder), focus: .name, else: .folder(id)) }
                Button("Rename") { select(.folder(id), focus: .name) }
                Button("Set Activation…") { select(.folder(id), focus: .activation) }
                moveMenu(.folder(id))
                Divider()
                Button("Delete…", role: .destructive) { delete(.folder(id)) }
            }
            .disabled(readOnly)
        case .connection(let id)?:
            if sessions.liveConnectionIDs.contains(id) {
                Button("Disconnect") { connections.disconnect(id) }
            }
            if sessions.session(for: id) != nil {
                Button("Show Session") { connections.showSession(id) }
            }
            if let session = sessions.session(for: id), sessions.canUpload(session.id) {
                Button("Upload File…") {
                    connections.showSession(id)
                    sessions.chooseFilesToUpload(to: session.id)
                }
            }
            if !sessions.liveConnectionIDs.contains(id) {
                Button("Connect") { connections.connect(id, false) }
            }
            Group {
                let favorite = connections.library.connection(id)?.favorite == true
                Button(favorite ? "Remove from Favorites" : "Add to Favorites") {
                    _ = connections.edit(connection: id) { $0.favorite = !favorite }
                }
                Button("Duplicate") { select(connections.duplicate(id).map(SidebarItem.connection), focus: .name, else: .connection(id)) }
                moveMenu(.connection(id))
                Divider()
                Button("Delete", role: .destructive) { delete(.connection(id)) }
            }
            .disabled(readOnly)
        case .snippetGroup(let id)?:
            if let group = editing.group(id) {
                Group {
                    Button("New Snippet") { addSnippet(to: group) }
                    Button("Rename") { select(.snippetGroup(id), focus: .name) }
                    Button(group.enabled ? "Disable" : "Enable") { editing.save(at: group) { $0.groups[$1].enabled.toggle() } }
                    Divider()
                    Button("Delete…", role: .destructive) { delete(.snippetGroup(id)) }
                }
                .disabled(editing.readOnly)
            }
        case .snippet(let id)?:
            if let snippet = editing.snippet(id) {
                Group {
                    Button("Duplicate") {
                        if let copy = editing.duplicateSnippet(snippet, connections: connections.library) { selection = .snippet(copy) }
                    }
                    Button(snippet.enabled ? "Disable" : "Enable") { editing.save(at: snippet) { $0.groups[$1].snippets[$2].enabled.toggle() } }
                    let others = editing.store.library.groups.filter { $0.id != editing.group(containing: id)?.id }
                    Menu("Move to Group") {
                        ForEach(others) { group in
                            Button(EditorRules.displayName(group.name)) { _ = editing.moveSnippet(id, to: group.id, at: nil, undo: undoManager) }
                        }
                    }
                    .disabled(others.isEmpty)
                }
                .disabled(editing.readOnly)
                // The keyword only, never the snippet's text.
                Button("Copy Keyword") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(snippet.keyword, forType: .string)
                }
                Divider()
                Button("Delete", role: .destructive) { delete(.snippet(id)) }
                    .disabled(editing.readOnly)
            }
        default:
            if items.isEmpty {
                Button("New Folder") { select(connections.addFolder(in: nil).map(SidebarItem.folder), focus: .name) }
                    .disabled(readOnly)
            }
        }
    }

    private func moveMenu(_ item: SidebarItem) -> some View {
        let library = connections.library
        return Menu("Move to…") {
            if case .folder(let id) = item, library.folderPath(of: id).count > 1 {
                Button("Top Level") { move(item, to: nil) }
                Divider()
            }
            ForEach(library.moveTargets(for: item)) { folder in
                Button(library.folderPath(of: folder.id).map(\.name).joined(separator: " / ")) {
                    move(item, to: folder.id)
                }
            }
        }
    }

    /// nil is an add that failed: `fallback`'s Details then shows why.
    private func select(_ item: SidebarItem?, focus field: EditorFocus, else fallback: SidebarItem? = nil) {
        guard let item else {
            if let fallback { selection = fallback }
            return
        }
        selection = item
        focus = field
    }

    /// Opens the group so the new snippet shows, then selects it; on failure the group's Details shows why.
    private func addSnippet(to group: SnippetGroup) {
        guard let id = editing.addSnippet(to: group, connections: connections.library) else { selection = .snippetGroup(group.id); return }
        expandedGroups.insert(group.name)
        selection = .snippet(id)
    }

    /// On failure the item is selected, so its Details shows why.
    private func move(_ item: SidebarItem, to destination: ConnectionFolder.ID?) {
        if !connections.move(item, to: destination, undo: undoManager) { selection = item }
    }

}

/// The sidebar items a drag carries; any other text is ignored.
private func sidebarItems(_ texts: [String]) -> [SidebarItem] {
    texts.compactMap(SidebarItem.init(dragText:))
}

/// A tab as a sidebar row, under Terminals or Agents: its label takes the click, with the tab's × after it and the
/// highlight on the one showing.
private struct TabRow<Label: View>: View {
    let tab: TerminalSession
    let selected: Bool
    let sessions: TerminalSessions
    /// The section's tabs, which a step moves among.
    let shown: [TerminalSession]
    let show: () -> Void
    /// nil: no × (an agent's row while the tabs are across the top).
    let close: (() -> Void)?
    @ViewBuilder let label: Label
    /// A dragged tab would land on this one.
    @State private var targeted = false
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 0) {
            label.padding(.vertical, 4)
                .selectsTab(isSelected: selected, show)
                .accessibilityAction(named: "Move Up") { sessions.move(tab.id, by: -1, among: shown) }
                .accessibilityAction(named: "Move Down") { sessions.move(tab.id, by: 1, among: shown) }
            if let close {
                Button(action: close) { Image(systemName: "xmark").font(.caption).padding(3) }
                    .buttonStyle(HoverButtonStyle())
                    .accessibilityLabel("Close \(tab.title)")
            }
        }
        // The highlight reaches past the text on both sides, which stays in line with the rows around it.
        .padding(.horizontal, 6)
        // A faint fill under the pointer, as on the tab bar's tabs: an agent's row isn't selected while the tabs are across
        // the top, so without it nothing showed the row could be clicked.
        .background(selected ? AnyShapeStyle(Color.accentColor.opacity(0.2))
                        : hovered ? AnyShapeStyle(.primary.opacity(0.06)) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovered = $0 }
        .overlay { if targeted { RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor) } }
        .padding(.horizontal, -6)
        // Its own type, not text: the connection and snippet lists would offer it a place between their rows.
        .draggable(TabDrag(id: tab.id))
        .dropDestination(for: TabDrag.self) { dragged, _ in
            guard let dragged = dragged.first else { return false }
            sessions.move(dragged.id, onto: tab.id)
            return true
        } isTargeted: { targeted = $0 }
    }
}

/// One agent's tab in the sidebar: its name across the row, with the state's glyph and how long it has lasted at the
/// end, and what the agent says it's working on under it, on up to two lines. The whole row takes the click (a plain
/// button's label needs the shape); the pointer over it shows all of it.
private struct AgentRow: View {
    let tab: TerminalSession

    var body: some View {
        if let state = tab.agentState {
            let topic = tab.agentTopic ?? tab.agentName ?? "watched"
            HStack(alignment: .top, spacing: 6) {
                AgentIcon(agent: tab.agentName, color: tab.color?.ui ?? Color.secondary).frame(width: 18).padding(.top, 1)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(tab.title).lineLimit(1)
                        Spacer(minLength: 4)
                        if state != .idle { AgentGlyph(state: state) }
                        // The time is read from the clock, so it needs its own tick.
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text(tab.agentSince.map { AgentWatch.elapsedText(.now - $0) } ?? "")
                                .font(.caption).monospacedDigit()
                                .foregroundStyle(state == .needsYou ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                                .accessibilityLabel(Self.stateText(state, since: tab.agentSince, now: .now))
                        }
                    }
                    Text(topic).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .contentShape(Rectangle())
            .help("\(tab.title)\n\(topic)\n\(AgentGlyph.text(state))")
            .accessibilityElement(children: .combine)
        }
    }

    /// "needs you · 2m".
    static func stateText(_ state: AgentWatch.State, since: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> String {
        guard let since else { return AgentGlyph.text(state) }
        return "\(AgentGlyph.text(state)) · \(AgentWatch.elapsedText(now - since))"
    }
}

private func sidebarRow(_ title: String, detail: String?, symbol: String, color: ItemColor? = nil, connected: Bool = false) -> some View {
    HStack {
        // The colour goes on the icon: as text, yellow or green is unreadable, and blue vanishes on the selection.
        Label {
            Text(title)
        } icon: {
            if let color { Image(systemName: symbol).foregroundStyle(color.ui) } else { Image(systemName: symbol) }
        }
        .lineLimit(1)
        if let detail {
            Text(detail).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1)
        }
        if connected {
            Spacer(minLength: 0)
            Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.green)
                .help("Connected").accessibilityLabel("Connected")
        }
    }
}

/// What the sidebar does with a drop, shared by every level of the tree.
private struct SidebarDrops {
    enum List { case connections, folders }
    /// Between rows of `container`'s list `among` (nil container: the top-level folders).
    let insert: (SidebarItem, ConnectionFolder.ID?, Int, List) -> Void
    /// Onto a folder's row.
    let into: (SidebarItem, ConnectionFolder.ID) -> Void
}

/// One folder and everything in it: its connections, then its subfolders, each a `FolderRows`.
/// Each list takes drops between its rows; the folder's own row takes drops into it.
private struct FolderRows: View {
    let folder: ConnectionFolder
    let namespace: KeywordNamespace
    let drops: SidebarDrops
    /// The nearest ancestor's colour, for anything in here without its own.
    let inherited: ItemColor?
    /// Connections with an established session.
    let established: Set<Connection.ID>
    /// Every open folder in the tree, shared by all levels so the sidebar can toggle one on double-click.
    @Binding var expanded: Set<ConnectionFolder.ID>
    @State private var targeted = false
    private var color: ItemColor? { folder.color ?? inherited }

    var body: some View {
        // An empty folder is a plain row: a DisclosureGroup would give it a pointless arrow.
        if folder.connections.isEmpty && folder.folders.isEmpty {
            label
        } else {
            DisclosureGroup(isExpanded: Binding(
                get: { expanded.contains(folder.id) },
                set: { if $0 { expanded.insert(folder.id) } else { expanded.remove(folder.id) } })
            ) {
                ForEach(folder.connections) { connection in
                    let node = ConnectionNode(connection: connection, inherited: color)
                    sidebarRow(node.title, detail: node.detail, symbol: node.symbol, color: node.color, connected: established.contains(connection.id))
                        .tag(node.id)
                        .draggable(node.id.dragText)
                }
                .dropDestination(for: String.self) { texts, index in
                    for item in sidebarItems(texts) { drops.insert(item, folder.id, index, .connections) }
                }
                ForEach(folder.folders) { child in
                    FolderRows(folder: child, namespace: namespace, drops: drops, inherited: color, established: established, expanded: $expanded)
                }
                .dropDestination(for: String.self) { texts, index in
                    for item in sidebarItems(texts) { drops.insert(item, folder.id, index, .folders) }
                }
            } label: {
                label
            }
        }
    }

    private var label: some View {
        let node = ConnectionNode(folder: folder, namespace)
        return sidebarRow(node.title, detail: node.detail, symbol: node.symbol, color: color)
            .tag(node.id)
            .draggable(node.id.dragText)
            .dropDestination(for: String.self) { texts, _ in
                for item in sidebarItems(texts) { drops.into(item, folder.id) }
                return true
            } isTargeted: { targeted = $0 }
            .background(targeted ? Color.accentColor.opacity(0.2) : .clear)
    }
}

/// How a folder or connection shows in the sidebar. A folder shows its effective activation string.
private struct ConnectionNode {
    let id: SidebarItem
    let title: String
    let detail: String?
    let symbol: String
    let color: ItemColor?

    init(folder: ConnectionFolder, _ namespace: KeywordNamespace) {
        id = .folder(folder.id)
        title = EditorRules.displayName(folder.name)
        detail = namespace.effectiveActivation(ofFolder: folder.id).string
        symbol = folder.icon.symbol
        color = folder.color
    }

    init(connection: Connection, inherited: ItemColor?) {
        id = .connection(connection.id)
        title = EditorRules.displayName(connection.name)
        detail = connection.activation.flatMap { $0.isEmpty ? nil : $0 }
        symbol = connection.type.symbol
        color = connection.color ?? inherited
    }
}
