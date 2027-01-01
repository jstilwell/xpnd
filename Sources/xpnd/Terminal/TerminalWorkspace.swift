import AppKit
import SwiftUI

/// The detail column while sessions are open: a row of tabs over the selected session's terminal. With none open, the
/// tab bar's + stays over `placeholder`.
struct TerminalWorkspace: View {
    let sessions: TerminalSessions
    /// nil: another local shell.
    let duplicate: (Connection.ID?) -> Void
    /// Re-applied to every host on change.
    let settings: BuiltInTerminalSettings
    /// Writes a desktop's display choice to its connection (the notch's "Set as default").
    let saveDisplay: (Connection.ID, RDPOptions.Display) -> Bool
    /// The sidebar button at the start of the tab bar: the window has no toolbar to hold one.
    let sidebarShown: Bool
    let toggleSidebar: () -> Void
    /// Mouse-over mode's sidebar, over the terminal below the tab bar.
    var edgeOverlay: AnyView?
    let fileSessions: FileSessions
    let editing: RemoteEditing
    let connectionName: (Connection.ID) -> String
    /// Under the tab bar while no tab is open.
    var placeholder: AnyView?
    /// A `.system` scheme is read when `apply` runs, so an appearance change re-applies too.
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredTab: TerminalSession.ID?
    /// The tab a dragged tab would land on.
    @State private var targetedTab: TerminalSession.ID?
    @AppStorage("filesDrawerWidth") private var drawerWidth = 280.0
    /// The width when a resize drag began.
    @State private var dragStartWidth: Double?
    @AppStorage("shellBelowHeight") private var belowHeight = 220.0
    /// The pasted images' thumbnail height, set with the grip at the row's corner.
    @AppStorage("pastedImageHeight") private var imageHeight = 80.0
    private static let imageHeights = 44.0...240.0
    @State private var dragStartImageHeight: Double?
    @State private var dragStartHeight: Double?

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()
            if let session = sessions.selectedSession {
                // Per-session ids, so switching tabs swaps the view and the new one takes the keyboard.
                // Both fill the tab: the terminal pads itself in its own background (Settings → Terminal), and a
                // desktop has its notch, inside the id, so a tab switch resets the hover. The Files drawer sits beside it.
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        TerminalHostView(view: session.host.view, focus: session.keyboardBelow && session.belowShown ? nil : session.host.focusView)
                            .overlay {
                                // A desktop draws black until it's up, and through an automatic retry.
                                if session.kind == .remoteDesktop, session.state == .running, !session.host.isEstablished {
                                    ProgressView("Connecting…").controlSize(.large).foregroundStyle(.white).colorScheme(.dark)
                                }
                            }
                            .overlay(alignment: .top) { notch(session) }
                            .overlay(alignment: .top) {
                                if let offer = session.passwordOffer { offerBanner(offer, session) } else { copiedBanner(session) }
                            }
                            .overlay(alignment: .topTrailing) {
                                if settings.showPastedImages { pastedImages(session) }
                            }
                            .overlay(alignment: .bottom) {
                                VStack(spacing: 6) {
                                    uploadBanner(session)
                                    editBanner(session)
                                }
                                .padding(.bottom, 10)
                            }
                            .id(session.id)
                        // The shell below (⌘J): under the tab's terminal, which shrinks, so its last lines stay in view.
                        if session.belowShown, let below = session.below {
                            belowHandle
                            TerminalHostView(view: below.view, focus: session.keyboardBelow ? below.focusView : nil)
                                .frame(height: belowHeight)
                                .id(ObjectIdentifier(below))
                        }
                    }
                    .overlay(alignment: .leading) { edgeOverlay }
                    .overlay(alignment: .trailing) { pastSessions(session) }
                    // The poll shows and hides it too, outside any withAnimation.
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: session.pastSessionsShown)
                    if AppSettings.shared.files.enabled, session.filesShown {
                        drawerHandle
                        FilesDrawer(session: session, fileSessions: fileSessions, editing: editing, connectionName: connectionName)
                            .frame(width: drawerWidth)
                            .id(session.id)
                    }
                }
                switch session.state {
                case .running: EmptyView()
                case .ended(let status):
                    // A desktop's end is `.disconnected`; an ended terminal reconnects with a fresh connect, passwords included.
                    endedBar(TerminalSessions.endedText(status), session) {
                        sessions.replaceOnNextOpen(session.id)
                        duplicate(session.connectionID)
                    }
                case .disconnected(let reason):
                    endedBar("Disconnected: \(reason)", session) { sessions.reconnect(session.id) }
                }
            } else {
                placeholder.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // With no tabs, ⌘W closes the window again.
        .background { if !sessions.sessions.isEmpty { shortcuts } }
        .onChange(of: settings) { applySettings() }
        .onChange(of: colorScheme) { applySettings() }
    }

    /// The tab's past sessions over the terminal's right edge: shown by the poll or the tab bar's button, or by the
    /// pointer at the edge in mouse-over mode.
    @ViewBuilder private func pastSessions(_ session: TerminalSession) -> some View {
        let mode = AppSettings.shared.pastSessions
        let panel = { PastSessionsPanel(session: session, sessions: sessions) }
        if mode == .hover, !session.pastSessions.isEmpty {
            HoverEdge(edge: .trailing, width: PastSessionsPanel.width,
                      inset: NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay),
                      shown: Binding(get: { session.pastSessionsShown }, set: { sessions.showPastSessions($0, in: session) }),
                      content: panel)
        } else if mode != .off, session.pastSessionsShown, !session.pastSessions.isEmpty {
            panel().edgePanel(.trailing, width: PastSessionsPanel.width)
        }
    }

    @ViewBuilder private func notch(_ session: TerminalSession) -> some View {
        if let host = session.host as? RDPHost {
            RDPNotch(model: host.notch).onAppear {
                if let id = session.connectionID { host.saveDisplay(to: id, with: saveDisplay) }
            }
        }
    }

    /// Ticks each second: the countdown, and it hides once the clipboard is cleared or copied over.
    @ViewBuilder private func copiedBanner(_ session: TerminalSession) -> some View {
        if let notice = session.copiedNotice {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = Int(notice.until.timeIntervalSince(context.date).rounded(.up))
                if left > 0, SecretClipboard.holdsSecret() {
                    HStack(spacing: 8) {
                        Image(systemName: "key.fill").foregroundStyle(.tint)
                        Text("\(notice.text) · ⌘V at the prompt · clears in \(left) s")
                        Button("Clear") {
                            SecretClipboard.clearIfOwned()
                            session.copiedNotice = nil
                        }
                        .controlSize(.small)
                    }
                    .bannerStyle()
                    .padding(.top, 6)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    /// The images pasted into the tab, newest first: up to four in view (narrower at large sizes), the rest a scroll
    /// away. The grip at the lower left resizes them; × empties the row.
    @ViewBuilder private func pastedImages(_ session: TerminalSession) -> some View {
        if !session.pastedImages.isEmpty {
            let width = (imageHeight * 1.45).rounded()
            HStack(alignment: .top, spacing: 4) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(session.pastedImages.reversed()) { image in
                            Group {
                                if let thumbnail = image.thumbnail {
                                    Image(nsImage: thumbnail).resizable().scaledToFill()
                                } else {
                                    Image(systemName: "photo").foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: width, height: imageHeight)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .help(image.url.lastPathComponent)
                            .accessibilityLabel("Pasted image")
                        }
                    }
                }
                .frame(width: min(640, CGFloat(min(session.pastedImages.count, 4)) * (width + 6) - 6), height: imageHeight)
                Button { session.pastedImages.removeAll() } label: {
                    Image(systemName: "xmark").padding(4).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("Clear pasted images")
                .accessibilityLabel("Clear pasted images")
            }
            .padding(6)
            .overlay(alignment: .bottomLeading) { imageGrip }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .shadow(radius: 2)
            .padding(.top, 8)
            .padding(.trailing, 18) // clear of the scroller
        }
    }

    /// The previews' resize grip: the row hangs from the top right, so dragging down and to the left grows it.
    private var imageGrip: some View {
        Image(systemName: "arrow.down.left")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(width: 14, height: 14)
            .contentShape(Rectangle())
            .onHover { inside in
                if !inside { return NSCursor.pop() }
                if #available(macOS 15, *) {
                    NSCursor.frameResize(position: .bottomLeft, directions: .all).push()
                } else {
                    NSCursor.resizeUpDown.push()
                }
            }
            .gesture(resizeDrag($imageHeight, start: $dragStartImageHeight, in: Self.imageHeights) { ($0.height - $0.width) / 2 })
            .help("Drag to resize the previews")
            .accessibilityElement()
            .accessibilityLabel("Preview size")
            .accessibilityValue("\(Int(imageHeight)) points")
            .accessibilityAdjustableAction { direction in
                let range = Self.imageHeights
                imageHeight = min(range.upperBound, max(range.lowerBound, imageHeight + (direction == .increment ? 20 : -20)))
            }
    }

    /// An upload under way (with Cancel) or its outcome, which a finished upload clears after a few seconds.
    @ViewBuilder private func uploadBanner(_ session: TerminalSession) -> some View {
        if let notice = session.uploadNotice {
            HStack(spacing: 8) {
                switch notice {
                case .running(let text):
                    ProgressView().controlSize(.small)
                    Text(text)
                    Button("Cancel") { session.uploadTask?.cancel() }
                case .done(let text):
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(text)
                case .failed(let text):
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(text)
                    Button("OK") { session.uploadNotice = nil }
                }
            }
            .controlSize(.small)
            .bannerStyle()
            .accessibilityElement(children: .combine)
            .task(id: notice) {
                guard case .done = notice, (try? await Task.sleep(for: .seconds(5))) != nil else { return }
                if session.uploadNotice == notice { session.uploadNotice = nil }
            }
        }
    }

    /// A save of a file opened from the drawer: Retry (and Save as Root on a refusal) when it didn't reach the server.
    @ViewBuilder private func editBanner(_ session: TerminalSession) -> some View {
        if let notice = session.editNotice {
            HStack(spacing: 8) {
                switch notice {
                case .saved(let text):
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(text)
                case .waiting(let text, let file):
                    Image(systemName: "clock.fill").foregroundStyle(.orange)
                    Text(text)
                    retryButtons(session, file, offerRoot: false)
                case .failed(let text, let file, let offerRoot):
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(text)
                    retryButtons(session, file, offerRoot: offerRoot)
                }
            }
            .controlSize(.small)
            .bannerStyle()
            .accessibilityElement(children: .combine)
            .task(id: notice) {
                guard case .saved = notice, (try? await Task.sleep(for: .seconds(5))) != nil else { return }
                if session.editNotice == notice { session.editNotice = nil }
            }
        }
    }

    @ViewBuilder private func retryButtons(_ session: TerminalSession, _ file: UUID, offerRoot: Bool) -> some View {
        Button("Retry") {
            session.editNotice = nil
            Task { await editing.retry(file) }
        }
        if offerRoot {
            Button("Save as Root") {
                session.editNotice = nil
                Task { await editing.retry(file, asRoot: true) }
            }
        }
        Button("OK") { session.editNotice = nil }
    }

    /// The drawer's left edge: drag to resize it.
    private var drawerHandle: some View {
        edgeHandle(vertical: true, resizeDrag($drawerWidth, start: $dragStartWidth, in: 220...600) { -$0.width })
    }

    /// The top edge of the shell below: drag to resize it.
    private var belowHandle: some View {
        edgeHandle(vertical: false, resizeDrag($belowHeight, start: $dragStartHeight, in: 100...600) { -$0.height })
    }

    /// A divider with an 8-point strip over it that takes the drag.
    private func edgeHandle(vertical: Bool, _ drag: some Gesture) -> some View {
        Divider()
            .overlay {
                Color.clear
                    .frame(width: vertical ? 8 : nil, height: vertical ? nil : 8)
                    .contentShape(Rectangle())
                    .onHover { inside in if inside { (vertical ? NSCursor.resizeLeftRight : .resizeUpDown).push() } else { NSCursor.pop() } }
                    .gesture(drag)
            }
            .accessibilityHidden(true)
    }

    /// Sets `value` from what it was when the drag began, since a drag's translation counts from there.
    private func resizeDrag(_ value: Binding<Double>, start: Binding<Double?>, in range: ClosedRange<Double>,
                            by change: @escaping (CGSize) -> Double) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { drag in
                let begin = start.wrappedValue ?? value.wrappedValue
                start.wrappedValue = begin
                value.wrappedValue = min(range.upperBound, max(range.lowerBound, begin + change(drag.translation)))
            }
            .onEnded { _ in start.wrappedValue = nil }
    }

    /// Send Password (⌘⇧P), or for an automatic offer a note that it goes in at the prompt.
    private func offerBanner(_ offer: PasswordOffer, _ session: TerminalSession) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = max(0, Int(offer.until.timeIntervalSince(context.date).rounded(.up)))
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "key.fill").foregroundStyle(.tint)
                    Text(offer.automatic
                         ? "\(offer.label) goes in at the next password prompt · \(left) s"
                         : "\(offer.label) ready · \(left) s")
                    Button(offer.automatic ? "Send Now" : "Send Password") {
                        offer.problem = offer.send(through: session.host) ? nil : "There's no password prompt at the cursor."
                    }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    Button("Cancel") { offer.finish(sent: false) }
                }
                .controlSize(.small)
                if let problem = offer.problem { InlineMessage(problem) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(radius: 2)
            .padding(.top, 6)
        }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            // With no tabs the sidebar column always shows, so there is nothing to toggle.
            if !sessions.sessions.isEmpty {
                Button(action: toggleSidebar) {
                    Image(systemName: "sidebar.left").frame(width: 28, height: 24)
                }
                .buttonStyle(.borderless)
                .help(sidebarShown ? "Hide Sidebar (⌃⌘S)" : "Show Sidebar: snippets and connections (⌃⌘S)")
                .accessibilityLabel(sidebarShown ? "Hide Sidebar" : "Show Sidebar")
                .padding(.leading, 6)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    if AppSettings.shared.tabsInSidebar {
                        // The tabs are in the sidebar: the bar names the one showing, for when the sidebar is hidden.
                        if let session = sessions.selectedSession {
                            HStack(spacing: 6) {
                                TabIcon(session: session)
                                Text(session.title).lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .accessibilityElement(children: .combine)
                        }
                    } else {
                        ForEach(sessions.sessions) { tab($0) }
                    }
                    Button { duplicate(nil) } label: {
                        Image(systemName: "plus").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .help("New Terminal Tab (⌘T)")
                    .accessibilityLabel("New Terminal Tab")
                }
                .padding(.horizontal, 6)
            }
            if let session = sessions.selectedSession {
                // Polled, like the drawer: the buttons follow the tab's login, which nothing observes.
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    // In a row: bare in a TimelineView they stack, and an SSH tab (which has both) made the bar taller.
                    HStack(spacing: 0) {
                        if session.below != nil || sessions.offersShellBelow(session) {
                            Button { sessions.toggleShellBelowSelected() } label: {
                                Image(systemName: session.belowShown ? "rectangle.bottomthird.inset.filled" : "rectangle.split.1x2")
                                    .frame(width: 28, height: 24)
                            }
                            .buttonStyle(.borderless)
                            .help(session.belowShown ? "Hide Shell Below (⌘J)" : "Show Shell Below: a second shell in this tab, in the same place (⌘J)")
                            .accessibilityLabel(session.belowShown ? "Hide Shell Below" : "Show Shell Below")
                        }
                        if AppSettings.shared.pastSessions != .off, !session.pastSessions.isEmpty {
                            let count = session.pastSessions.count
                            let agents = PastSessionsPanel.agents(in: session.pastSessions)
                            Button {
                                sessions.showPastSessions(!session.pastSessionsShown, in: session)
                            } label: {
                                HStack(spacing: 3) {
                                    ForEach(agents, id: \.self) { agent in
                                        AgentIcon(agent: agent.program).scaleEffect(0.8)
                                    }
                                    Text("\(count)").monospacedDigit()
                                }
                                .padding(.horizontal, 6).frame(height: 24).contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .help(session.pastSessionsShown
                                  ? "Hide Past Sessions"
                                  : agents.count == 1
                                      ? "Past \(agents[0].displayName) sessions in this folder"
                                      : "Past sessions in this folder")
                            .accessibilityLabel(count == 1 ? "1 past session" : "\(count) past sessions")
                        }
                        if session.offersFiles {
                            Button { session.filesShown.toggle() } label: {
                                Image(systemName: session.filesShown ? "folder.fill" : "folder").frame(width: 28, height: 24)
                            }
                            .buttonStyle(.borderless)
                            .help(session.filesShown ? "Hide Files (⌥⌘F)" : "Show Files: browse and edit this server's files (⌥⌘F)")
                            .accessibilityLabel(session.filesShown ? "Hide Files" : "Show Files")
                        }
                    }
                    .padding(.trailing, 6)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func tab(_ session: TerminalSession) -> some View {
        let isSelected = session.id == sessions.selected
        return HStack(spacing: 0) {
            HStack(spacing: 6) {
                TabIcon(session: session)
                Text(session.title).lineLimit(1)
                // Its state after the name, in a slot that is there while idle too, so the tab keeps its width.
                if let state = session.agentState { AgentGlyph(state: state).frame(width: 16, height: 12) }
                if !session.isLive {
                    Text("ended").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .padding(.vertical, 4)
            .selectsTab(isSelected: isSelected) { sessions.selected = session.id }
            .accessibilityAction(named: "Move Left") { sessions.move(session.id, by: -1) }
            .accessibilityAction(named: "Move Right") { sessions.move(session.id, by: 1) }
            Button { close(session) } label: { Image(systemName: "xmark").font(.caption).padding(3) }
                .buttonStyle(HoverButtonStyle())
                .accessibilityLabel("Close \(session.title)")
                .padding(.trailing, 7)
        }
        .buttonStyle(.plain)
        .background(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.2))
                        : hoveredTab == session.id ? AnyShapeStyle(.primary.opacity(0.06)) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 6))
        .overlay { if targetedTab == session.id { RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor) } }
        .onHover { inside in
            if inside { hoveredTab = session.id } else if hoveredTab == session.id { hoveredTab = nil }
        }
        .contextMenu { TabMenu(session: session, sessions: sessions, duplicate: duplicate) { close(session) } }
        .draggable(TabDrag(id: session.id))
        .dropDestination(for: TabDrag.self) { dragged, _ in
            guard let dragged = dragged.first else { return false }
            sessions.move(dragged.id, onto: session.id)
            return true
        } isTargeted: { targetedTab = $0 ? session.id : targetedTab == session.id ? nil : targetedTab }
    }

    private func endedBar(_ text: String, _ session: TerminalSession, reconnect: @escaping () -> Void) -> some View {
        HStack {
            Text(text)
            Spacer()
            Button("Reconnect", action: reconnect)
            Button("Close") { close(session) }
        }
        .padding(8)
        .background(.bar)
    }

    /// Hidden buttons, so the shortcuts beat the Window menu's ⌘W while tabs show (verified: a
    /// SwiftUI shortcut in the key window is offered before the main menu).
    private var shortcuts: some View {
        Group {
            Button("Close Tab") { sessions.shortcut { if let session = sessions.selectedSession { close(session) } } }
                .keyboardShortcut("w", modifiers: .command)
            // ⌘⇧] arrives as "}": SwiftUI never matches "]" with .shift.
            Button("Next Tab") { sessions.shortcut { cycle(1) } }.keyboardShortcut("}", modifiers: .command)
            Button("Previous Tab") { sessions.shortcut { cycle(-1) } }.keyboardShortcut("{", modifiers: .command)
            ForEach(1...9, id: \.self) { number in
                Button("Tab \(number)") {
                    sessions.shortcut {
                        if sessions.sessions.indices.contains(number - 1) { sessions.selected = sessions.sessions[number - 1].id }
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
            }
            // Only on a desktop tab, so a terminal still receives ⌘⇧N. A real ⌘⇧N matches "n" with .shift, not "N".
            if let notch = (sessions.selectedSession?.host as? RDPHost)?.notch {
                Button("Toggle Notch") { sessions.shortcut { notch.isExpanded.toggle() } }.keyboardShortcut("n", modifiers: [.command, .shift])
            }
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func cycle(_ step: Int) {
        let all = sessions.sessions
        guard let index = all.firstIndex(where: { $0.id == sessions.selected }) else { return }
        sessions.selected = all[(index + step + all.count) % all.count].id
    }

    private func close(_ session: TerminalSession) {
        confirmClose(session, in: sessions, editing: editing, window: session.host.view.window)
    }

    private func applySettings() {
        for session in sessions.sessions { session.host.apply(settings) }
    }
}

extension TerminalSessions {
    var selectedSession: TerminalSession? { sessions.first { $0.id == selected } }

    /// What every hidden shortcut runs through. It fires before the desktop's `performKeyEquivalent:`, so the
    /// selected tab must hear that ⌘ was used, or releasing it taps the Windows key.
    func shortcut(_ action: () -> Void) {
        selectedSession?.host.noteCommandUsed()
        action()
    }

    /// Gives the selected tab's terminal the keyboard.
    func focusSelected() {
        guard let view = selectedSession?.host.focusView else { return }
        view.window?.makeFirstResponder(view)
    }

    /// Takes the keyboard from the selected tab's terminal (or its shell below), if it has it.
    func resignFocus() {
        guard let session = selectedSession, let window = session.host.view.window, let responder = window.firstResponder as? NSView,
              responder.isDescendant(of: session.host.view) || session.below.map({ responder.isDescendant(of: $0.view) }) == true
        else { return }
        window.makeFirstResponder(nil)
    }

    /// ⌘J, View → Show Shell Below and the tab bar's button, for the selected tab: `toggleShellBelow`, with the
    /// keyboard following. A shell just shown takes the keyboard as it joins the window (`TerminalHostView`).
    func toggleShellBelowSelected() {
        guard let session = selectedSession else { return }
        let window = session.host.view.window
        let responder = window?.firstResponder as? NSView
        let isBelow = session.below.map { responder?.isDescendant(of: $0.view) == true } ?? false
        guard let toBelow = toggleShellBelow(session.id, keyboardIsBelow: isBelow) else { return }
        if let view = toBelow ? session.below?.focusView : session.host.focusView, view.window != nil {
            window?.makeFirstResponder(view)
        }
    }
}

/// A tab being dragged to a new place, in the tab bar or the sidebar. Not text, which the sidebar's connection and
/// snippet lists take between their rows (see `SidebarSection`).
struct TabDrag: Codable, Transferable {
    let id: TerminalSession.ID
    // shortcut: borrows the JSON type, as SidebarSection does; declare one in Info.plist if a JSON drop ever means something here
    static var transferRepresentation: some TransferRepresentation { CodableRepresentation(contentType: .json) }
}

extension View {
    /// A tab's click, in place of a Button: a button keeps the whole mouse-down, so a tab inside one never started a
    /// drag (0.16.0, in the tab bar and the sidebar). The shape makes the padding clickable too, as a button's label
    /// needed; VoiceOver still finds a button.
    func selectsTab(isSelected: Bool, _ select: @escaping () -> Void) -> some View {
        contentShape(Rectangle())
            .onTapGesture(perform: select)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, select)
    }
}

/// A tab's icon: the agent's own when one runs in it, else a terminal or a desktop. The connection's colour goes on
/// the icon: as text, yellow or green is unreadable on a light bar.
struct TabIcon: View {
    let session: TerminalSession

    var body: some View {
        Group {
            if session.agentState != nil {
                AgentIcon(agent: session.agentName, color: session.color?.ui ?? Color.secondary)
            } else {
                Image(systemName: session.kind == .remoteDesktop ? "pc" : "terminal")
                    .foregroundStyle(session.color?.ui ?? Color.secondary)
            }
        }
        .frame(width: 18)
    }
}

/// A tab's menu, on its chip in the tab bar and on its row in the sidebar.
struct TabMenu: View {
    let session: TerminalSession
    let sessions: TerminalSessions
    let duplicate: (Connection.ID?) -> Void
    let close: () -> Void

    var body: some View {
        Button("Duplicate") { duplicate(session.connectionID) }
        // For what xpnd doesn't recognise by itself: another agent, a long build.
        if session.kind == .terminal, session.isLive, session.agentName == nil {
            Button(session.watched ? "Stop Watching" : "Watch This Tab") { session.watched.toggle() }
        }
        if sessions.canUpload(session.id) {
            Button("Upload File…") {
                sessions.selected = session.id
                sessions.chooseFilesToUpload(to: session.id)
            }
        }
        Button("Close", action: close)
    }
}

/// Closes a tab. The last tab of a connection with edits the server hasn't got asks about those; else a running tab
/// asks to be terminated, unless Settings → Terminal says not to and no upload would be cut off.
@MainActor func confirmClose(_ session: TerminalSession, in sessions: TerminalSessions, editing: RemoteEditing, window: NSWindow?) {
    let servers = session.connections
        .filter { TerminalSessions.lastTab(of: $0, closing: session.id, in: sessions.sessions) && editing.hasUnsent($0) }
        .map { id in editing.edited.values.first { $0.connectionID == id }?.connectionName ?? session.name }
    if !servers.isEmpty { return confirmUnsentEdits(on: servers.sorted(), in: window) { sessions.close(session.id) } }
    let asks = AppSettings.shared.builtInTerminal.confirmsClose, uploading = session.files?.isUploading == true
    guard session.isLive, asks || uploading else { return sessions.close(session.id) }
    confirmTerminate(count: 1, in: window, suppressible: asks, uploading: uploading) { sessions.close(session.id) }
}

/// "Terminate N sessions?" with Terminate / Cancel, as a sheet on `window` when there is one. `suppressible` (closing
/// one tab) adds "Don't ask again", which a Terminate turns into Settings → Terminal's "Ask before closing" off.
@MainActor func confirmTerminate(count: Int, in window: NSWindow?, suppressible: Bool = false, uploading: Bool = false,
                                 then terminate: @escaping @MainActor () -> Void) {
    let alert = terminateAlert(count: count, suppressible: suppressible)
    if uploading { alert.informativeText = "A file is still uploading. Only part of it would be on the server." }
    let answered = { (response: NSApplication.ModalResponse) in
        guard response == .alertFirstButtonReturn else { return }
        if suppressible, alert.suppressionButton?.state == .on { AppSettings.shared.builtInTerminal.confirmsClose = false }
        terminate()
    }
    guard let window else { return answered(alert.runModal()) }
    alert.beginSheetModal(for: window) { answered($0) }
}

@MainActor func terminateAlert(count: Int, suppressible: Bool) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = TerminalSessions.terminateQuestion(count: count)
    alert.addButton(withTitle: "Terminate").hasDestructiveAction = true
    alert.addButton(withTitle: "Cancel")
    alert.showsSuppressionButton = suppressible
    alert.suppressionButton?.title = "Don't ask again"
    return alert
}

extension View {
    /// The capsule every banner over a tab sits in.
    func bannerStyle() -> some View {
        padding(.horizontal, 12).padding(.vertical, 6).background(.regularMaterial, in: Capsule()).shadow(radius: 2)
    }
}

/// Hosts a session's terminal view, and makes it first responder when it joins the window, which
/// is when a tab is opened or selected.
private struct TerminalHostView: NSViewRepresentable {
    let view: NSView
    /// The view in `view` that takes the keyboard as it joins the window; nil leaves the keyboard where it is.
    let focus: NSView?

    func makeNSView(context: Context) -> FocusingContainer {
        let container = FocusingContainer()
        container.focus = focus
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        return container
    }

    func updateNSView(_ nsView: FocusingContainer, context: Context) {}

    final class FocusingContainer: NSView {
        weak var focus: NSView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window, let focus { window.makeFirstResponder(focus) }
        }
    }
}
