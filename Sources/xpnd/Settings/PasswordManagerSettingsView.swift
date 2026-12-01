import SwiftUI

/// Keychain or 1Password for new credentials; 1Password's status, account and `op` path; the global credentials.
struct PasswordManagerSettingsView: View {
    @Bindable var settings: AppSettings
    let editing: ConnectionEditing
    /// nil while checking.
    @State private var status: ProviderStatus?
    @State private var path = ""
    @State private var pathProblem: String?
    @FocusState private var editingPath: Bool

    var body: some View {
        let library = editing.library
        Form {
            Section {
                Toggle("Use the macOS Keychain instead of 1Password", isOn: $settings.usesKeychain)
                Text(settings.usesKeychain
                     ? "New passwords are saved in your login keychain from Choose… → New Password. Credentials already picked from 1Password keep using it. SSH keys stay in ~/.ssh."
                     : "For when you don't use 1Password. Credentials you've already picked keep working.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !settings.usesKeychain { onePasswordSection }
            Section {
                CredentialRow(title: "Login", editing: editing,
                              resolved: library.credential.map { ResolvedCredential(ref: $0, source: .connection) },
                              own: library.credential) { ref in editing.save { $0.credential = ref; return true } }
                CredentialRow(title: "Sudo", editing: editing, resolved: Self.globalSudo(library),
                              own: library.sudoCredential) { ref in editing.save { $0.sudoCredential = ref; return true } }
                Toggle("Use the login for sudo", isOn: Binding(
                    get: { library.sudoUsesLogin },
                    set: { on in editing.save { $0.sudoUsesLogin = on; return true } }))
                Text("Off, sudo is only filled in where a folder or connection sets its own.")
                    .font(.callout).foregroundStyle(.secondary)
                if let problem = editing.saveProblem ?? (editing.readOnly ? "Fix connections.yaml to change these." : nil) {
                    InlineMessage(problem)
                }
            } header: {
                Text("Global credentials")
            } footer: {
                Text("Used by every folder and connection that doesn't set its own.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .disabled(editing.readOnly)
        }
        .formStyle(.grouped)
        .onAppear { path = settings.onePasswordPath ?? "" }
        .onDisappear(perform: savePath)
        .task(id: settings.usesKeychain) { if !settings.usesKeychain { await check() } }
    }

    private var onePasswordSection: some View {
        Section("1Password") {
            LabeledContent("Status") {
                HStack {
                    statusText
                    Button(status == nil ? "Checking…" : "Refresh") { Task { await check() } }
                        .controlSize(.small).disabled(status == nil)
                }
            }
            switch status {
            case .notInstalled?:
                Text("Install the 1Password CLI (op), enter where it is below, or turn on the Keychain above.")
                    .font(.callout).foregroundStyle(.secondary)
            case .notSignedIn(let message)?:
                Text(message).font(.callout).textSelection(.enabled)
                Text("In 1Password → Settings → Developer, turn on “Integrate with 1Password CLI”. If it's already on, unlock 1Password and press Refresh.")
                    .font(.callout).foregroundStyle(.secondary)
            case .chooseAccount(let accounts)?:
                Text("You have more than one 1Password account. Choose yours; xpnd never guesses.")
                    .font(.callout).foregroundStyle(.secondary)
                accountPicker(accounts, selected: "")
            case .ready(let accounts)?:
                accountPicker(accounts, selected: accounts.first { $0.id == settings.onePasswordAccount }?.id ?? accounts.first?.id ?? "")
            case nil:
                EmptyView()
            }
            LabeledContent("op path") {
                VStack(alignment: .trailing, spacing: 4) {
                    TextField("op path", text: $path, prompt: Text("/opt/homebrew/bin/op"))
                        .labelsHidden()
                        .focused($editingPath)
                        .onSubmit(savePath)
                        .onChange(of: editingPath) { if !editingPath { savePath() } }
                    if let pathProblem { InlineMessage(pathProblem) }
                }
            }
            Text("Leave empty to look in /opt/homebrew/bin and /usr/local/bin. It saves when you press Return or leave the field.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var statusText: some View {
        switch status {
        case nil: ProgressView().controlSize(.small)
        case .notInstalled?: status("1Password CLI not found", "xmark.circle", .red)
        case .notSignedIn?: status("Not signed in, or integration off", "exclamationmark.triangle", .orange)
        case .chooseAccount?: Label("Choose your account", systemImage: "person.crop.circle.badge.questionmark")
        case .ready?: status("Ready", "checkmark.circle", .green)
        }
    }

    /// The colour on the icon only: as text, green or orange fails contrast on a light form.
    private func status(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label { Text(text) } icon: { Image(systemName: symbol).foregroundStyle(color) }
    }

    /// Choosing re-checks, so the probe (and 1Password's approval prompt) is for that account.
    private func accountPicker(_ accounts: [ProviderAccount], selected: String) -> some View {
        Picker("Account", selection: Binding(get: { selected }, set: { id in
            settings.onePasswordAccount = id
            Task { await check() }
        })) {
            if selected.isEmpty { Text("Choose…").tag("") }
            ForEach(accounts, id: \.id) { Text($0.email).tag($0.id) }
        }
    }

    /// The sudo slot falls back to the global login credential when that has a password.
    private static func globalSudo(_ library: ConnectionLibrary) -> ResolvedCredential? {
        if let sudo = library.sudoCredential { return ResolvedCredential(ref: sudo, source: .connection) }
        guard library.sudoUsesLogin else { return nil }
        return library.credential.flatMap { $0.hasPassword ? ResolvedCredential(ref: $0, source: .login) : nil }
    }

    private func check() async {
        status = nil
        status = await editing.provider.status(account: settings.onePasswordAccount)
    }

    private func savePath() {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        guard trimmed.isEmpty || (trimmed.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: trimmed)) else {
            pathProblem = "There's no program at that path. Enter the full path to op."
            return
        }
        pathProblem = nil
        let new = trimmed.isEmpty ? nil : trimmed
        guard new != settings.onePasswordPath else { return }
        settings.onePasswordPath = new
        Task { await check() }
    }
}
