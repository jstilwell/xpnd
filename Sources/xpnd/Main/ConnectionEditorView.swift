import SwiftUI

/// A connection's Details. Every field saves at once; port and activation keep what's typed in
/// the field while it has a problem, and save once it's valid.
struct ConnectionEditorView: View {
    let editing: ConnectionEditing
    let connection: Connection
    /// The connection has a running session; Connect becomes Disconnect.
    let live: Bool
    let hasSession: Bool
    /// A field the sidebar asked to focus; consumed here.
    @Binding var focus: EditorFocus?
    /// Asks, then deletes this connection.
    let delete: () -> Void

    private enum JumpChoice: Hashable { case none, connection(Connection.ID), other }

    @FocusState private var focused: EditorFocus?
    @State private var portText = ""
    @State private var activationText = ""
    /// Other… stays chosen while its address is empty.
    @State private var otherChosen = false
    /// Why the last jump host picked was refused.
    @State private var jumpNote: String?
    /// The saved jump host's problem, worked out once per library change rather than per render.
    @State private var storedJumpProblem: String?

    var body: some View {
        let library = editing.library
        let namespace = editing.namespace
        let login = library.loginCredential(for: connection.id)
        VStack(spacing: 0) {
            Form {
                Section {
                    CommittingTextField("Name", text: connection.name) { name in editing.edit(connection: connection.id) { $0.name = name } }
                        .focused($focused, equals: .name)
                    Picker("Type", selection: binding(\.type)) {
                        Text("SSH").tag(ConnectionType.ssh)
                        Text("VNC").tag(ConnectionType.vnc)
                        Text("RDP").tag(ConnectionType.rdp)
                    }
                    field(problem: connection.host.trimmingCharacters(in: .whitespaces).isEmpty ? "A host is required." : nil) {
                        CommittingTextField("Host", text: connection.host) { host in
                            // A pasted address often brings an invisible space, which ssh reads as part of the name.
                            editing.edit(connection: connection.id) { $0.host = host.trimmingCharacters(in: .whitespacesAndNewlines) }
                        }
                    }
                    field(problem: EditorRules.parsePort(portText, type: connection.type).problem) {
                        TextField("Port", text: Binding(get: { portText }, set: editPort), prompt: Text(String(connection.type.defaultPort)))
                    }
                    CommittingTextField("Username", text: connection.username ?? "", prompt: Text(login?.ref.username ?? "")) { name in
                        editing.edit(connection: connection.id) { $0.username = name.isEmpty ? nil : name }
                    }
                    if connection.type == .rdp {
                        // A username like CORP\me or me@corp.local carries its domain, so the field would mislead.
                        if let carried = RDPLogin.carriedDomain(in: connection.username ?? login?.ref.username ?? "") {
                            LabeledContent("Domain") {
                                Text(carried.isEmpty ? "Part of the username" : carried).foregroundStyle(.secondary)
                            }
                        } else {
                            CommittingTextField("Domain", text: connection.domain ?? "") { text in
                                editing.edit(connection: connection.id) { $0.domain = text.isEmpty ? nil : text }
                            }
                        }
                    }
                    field(problem: activationProblem(namespace),
                          note: activationText.isEmpty ? nil : namespace.hidingNote(activationText, for: .connection(connection.id))) {
                        TextField("Activation string", text: $activationText, prompt: Text("None"))
                            .commitsOnPause(activationText, saveActivation)
                            .focused($focused, equals: .activation)
                    }
                    ColorChoice(own: connection.color,
                                inherited: library.path(of: connection.id).last.flatMap { library.color(for: .folder($0.id)) }) { color in
                        editing.edit(connection: connection.id) { $0.color = color }
                    }
                    Toggle("Favorite", isOn: binding(\.favorite))
                        .help("Favorites are listed first in the connection launcher.")
                }
                Section("Credentials") {
                    CredentialRow(title: "Login", editing: editing, resolved: login, own: connection.credential) { ref in
                        editing.edit(connection: connection.id) { $0.credential = ref }
                    }
                    // sudo is an SSH thing; a Windows or VNC host has nowhere to use it.
                    if connection.type == .ssh {
                        CredentialRow(title: "Sudo", editing: editing, resolved: library.sudoCredential(for: connection.id),
                                      own: connection.sudoCredential) { ref in
                            editing.edit(connection: connection.id) { $0.sudoCredential = ref }
                        }
                    }
                }
                if connection.type == .ssh { advanced(library) }
                if connection.type == .rdp { rdpOptions }
                Section("Notes") {
                    CommittingTextField("Notes", text: connection.notes ?? "", prompt: Text("Anything to remember about this host"),
                                        axis: .vertical) { notes in
                        editing.edit(connection: connection.id) { $0.notes = notes.isEmpty ? nil : notes }
                    }
                    .labelsHidden()
                    .lineLimit(3...12)
                }
            }
            .formStyle(.grouped)
            .textFieldStyle(.roundedBorder) // a border and focus ring show where typing goes
            .disabled(editing.readOnly)
            HStack {
                // Here as well as in the sidebar's menu, which a first look doesn't find.
                Button("Delete Connection", systemImage: "minus", role: .destructive, action: delete).disabled(editing.readOnly)
                Spacer()
                if hasSession { Button("Show Session") { editing.showSession(connection.id) } }
                if live {
                    Button("Disconnect") { editing.disconnect(connection.id) }
                } else {
                    Button("Connect") { editing.connect(connection.id, false) }
                }
            }
            .padding(8)
        }
        .onAppear {
            portText = connection.port.map(String.init) ?? ""
            activationText = connection.activation ?? ""
        }
        .onChange(of: connection.port) {
            // Our own saves match the field; anything else came from the file.
            let typed = EditorRules.parsePort(portText, type: connection.type)
            if typed.problem != nil || typed.port != connection.port { portText = connection.port.map(String.init) ?? "" }
        }
        .onChange(of: connection.type) { old, _ in
            // A typed 22 is stored as "the default", so on VNC the field would show 22 and connect on 5900. The old
            // type's default goes, to show the new one's; any other port is kept for the new type.
            if Int(portText.trimmingCharacters(in: .whitespaces)) == old.defaultPort { portText = "" } else { editPort(portText) }
        }
        .onChange(of: editing.library, initial: true) {
            storedJumpProblem = Self.jumpProblem(of: connection.id, in: editing.library)
        }
        .onChange(of: connection.activation) {
            if (connection.activation ?? "") != activationText { activationText = connection.activation ?? "" }
        }
        .onChange(of: focus, initial: true) {
            guard let request = focus else { return }
            focus = nil
            // Best-effort: the next turn, once this view is in the window.
            Task { focused = request }
        }
    }

    private var rdpOptions: some View {
        Section {
            DisclosureGroup("RDP options") {
                Form {
                    RDPFields(options: Binding(get: { connection.rdp ?? RDPOptions() }, set: { options in
                        editing.edit(connection: connection.id) { $0.rdp = options }
                    }), defaults: AppSettings.shared.remoteDesktop)
                    gatewaySection
                }
                .formStyle(.grouped)
            }
        }
    }

    /// No host means no gateway; the credential falls back to the connection's own. Clearing the host to retype it keeps
    /// the port and credential set (an empty host connects without a gateway, `RDPOptions.resolved`).
    private var gatewaySection: some View {
        let gateway = connection.rdp?.gateway
        return Section("Gateway") {
            CommittingTextField("Gateway host", text: gateway?.host ?? "", prompt: Text("None")) { typed in
                let host = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                editing.edit(connection: connection.id) {
                    var options = $0.rdp ?? RDPOptions()
                    if options.gateway == nil { options.gateway = .init(host: host) } else { options.gateway?.host = host }
                    if host.isEmpty, options.gateway == .init(host: "") { options.gateway = nil }
                    $0.rdp = options
                }
            }
            if let gateway {
                TextField("Gateway port", value: Binding(get: { gateway.port }, set: { port in
                    editing.edit(connection: connection.id) { $0.rdp?.gateway?.port = min(max(1, port), 65535) }
                }), format: .number.grouping(.never))
                CredentialRow(title: "Gateway login", editing: editing,
                              resolved: gateway.credential.map { ResolvedCredential(ref: $0, source: .connection) }
                                  ?? editing.library.loginCredential(for: connection.id).map { ResolvedCredential(ref: $0.ref, source: .login) },
                              own: gateway.credential) { ref in
                    editing.edit(connection: connection.id) { $0.rdp?.gateway?.credential = ref }
                }
            }
        }
    }

    @ViewBuilder private func advanced(_ library: ConnectionLibrary) -> some View {
        let candidates = library.allConnections.filter { $0.type == .ssh && $0.id != connection.id }
        Section("Advanced") {
            field(problem: jumpNote ?? storedJumpProblem) {
                Picker("Jump host", selection: Binding(get: { jumpChoice }, set: chooseJump)) {
                    Text("None").tag(JumpChoice.none)
                    ForEach(candidates) { Text($0.name).tag(JumpChoice.connection($0.id)) }
                    if case .connection(let id)? = connection.jumpHost, !candidates.contains(where: { $0.id == id }) {
                        Text("Missing connection").tag(JumpChoice.connection(id))
                    }
                    Divider()
                    Text("Other…").tag(JumpChoice.other)
                }
            }
            if jumpChoice == .other {
                CommittingTextField("Jump host address", text: { if case .text(let text)? = connection.jumpHost { text } else { "" } }(),
                                    prompt: Text("user@host:port")) { typed in
                    let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                    otherChosen = true
                    editing.edit(connection: connection.id) { $0.jumpHost = text.isEmpty ? nil : .text(text) }
                }
            }
            field(problem: (try? ShellQuote.split(connection.sshOptions)) == nil ? SSHCommandError.unbalancedQuote.message : nil) {
                CommittingTextField("SSH options", text: connection.sshOptions, prompt: Text("-o ServerAliveInterval=30")) { options in
                    editing.edit(connection: connection.id) { $0.sshOptions = options }
                }
            }
            Toggle("Auto-sudo", isOn: binding(\.autoSudo))
        }
    }

    /// `note`: shown when there's no problem, as a warning that doesn't stop the save.
    private func field(problem: String?, note: String? = nil, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            content()
            if let problem { InlineMessage(problem) } else if let note {
                InlineMessage(note, .note)
            }
        }
    }

    private func binding<T>(_ key: WritableKeyPath<Connection, T>) -> Binding<T> {
        Binding(get: { connection[keyPath: key] }, set: { value in editing.edit(connection: connection.id) { $0[keyPath: key] = value } })
    }

    private func editPort(_ text: String) {
        portText = text
        let typed = EditorRules.parsePort(text, type: connection.type)
        guard typed.problem == nil, typed.port != connection.port else { return }
        editing.edit(connection: connection.id) { $0.port = typed.port }
    }

    /// Empty means none, which is always allowed.
    private func activationProblem(_ namespace: KeywordNamespace) -> String? {
        activationText.isEmpty ? nil : namespace.problem(activationText, for: .connection(connection.id))
    }

    private func saveActivation() {
        let new = activationText.isEmpty ? nil : activationText
        guard activationProblem(editing.namespace) == nil, new != connection.activation else { return }
        editing.edit(connection: connection.id) { $0.activation = new }
    }

    private var jumpChoice: JumpChoice {
        switch connection.jumpHost {
        case .connection(let id)?: .connection(id)
        case .text?: .other
        case nil: otherChosen ? .other : .none
        }
    }

    /// A hand-edited jump host can be missing, keyless, or a loop.
    private static func jumpProblem(of connection: Connection.ID, in library: ConnectionLibrary) -> String? {
        guard case .connection(let id)? = library.connection(connection)?.jumpHost else { return nil }
        return EditorRules.jumpHostProblem(id, for: connection, in: library)
    }

    private func chooseJump(_ choice: JumpChoice) {
        switch choice {
        case .none:
            otherChosen = false
            jumpNote = nil
            editing.edit(connection: connection.id) { $0.jumpHost = nil }
        case .other:
            otherChosen = true
            jumpNote = nil
            if case .connection? = connection.jumpHost { editing.edit(connection: connection.id) { $0.jumpHost = nil } }
        case .connection(let id):
            // Refused choices aren't saved, so the picker shows the saved one again.
            if let problem = EditorRules.jumpHostProblem(id, for: connection.id, in: editing.library) {
                jumpNote = problem
                return
            }
            otherChosen = false
            jumpNote = nil
            editing.edit(connection: connection.id) { $0.jumpHost = .connection(id) }
        }
    }
}
