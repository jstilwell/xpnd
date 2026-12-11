import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Which apps count as a terminal, and what connecting does when none is in front. Saves at once.
struct TerminalSettingsView: View {
    @Bindable var settings: AppSettings
    @State private var selection: Set<String> = []
    @State private var addProblem: String?
    /// The custom template being typed; saved on Return or leaving the field, and only without a problem.
    @State private var template = ""
    @FocusState private var editingTemplate: Bool
    /// Local, so Custom can be chosen before its template is runnable.
    @State private var mode = Mode.preset(.terminal, newTab: false)

    /// A Picker tag: the custom template lives in `template`, not here.
    private enum Mode: Hashable {
        case preset(TerminalPreset, newTab: Bool), custom, builtIn
    }

    private static let modes: [Mode] = [.builtIn] + TerminalPreset.allCases.flatMap { preset in
        [Mode.preset(preset, newTab: false)] + (preset.supportsTabs ? [.preset(preset, newTab: true)] : [])
    } + [.custom]

    var body: some View {
        Form {
            Section {
                Picker("Open in", selection: $mode) {
                    ForEach(Self.modes, id: \.self) { Text(Self.label($0)).tag($0) }
                }
                .onChange(of: mode) { save() }
                if mode == .custom {
                    TextField("Command", text: $template, prompt: Text("tmux new-window {command}"))
                        .font(.body.monospaced())
                        .focused($editingTemplate)
                        .onSubmit(save)
                        // Not on each keystroke, which would save every valid prefix on the way.
                        .onChange(of: editingTemplate) { if !editingTemplate { save() } }
                    if let problem = templateProblem {
                        InlineMessage(problem + " Not saved until it's valid; xpnd keeps using your previous choice.")
                    }
                    Text("""
                        Runs with /bin/sh. {command} is inserted already quoted, so leave it outside quotes. \
                        Examples: tmux new-window {command} · alacritty -e sh -c {command}
                        Warp: use a custom command.
                        """)
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
            } header: {
                Text("Opening connections")
            } footer: {
                Text("Used when none of the terminal apps below is in front.").font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Open a terminal tab when xpnd starts", isOn: $settings.builtInTerminal.openAtLaunch)
                VStack(alignment: .leading) {
                    Toggle("Open connections in the terminal you're using", isOn: $settings.builtInTerminal.connectInCurrentTab)
                    Text("When the selected tab is a shell at its prompt, a connection runs there; otherwise it gets a new tab.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                LabeledContent("Start new terminals in") {
                    HStack {
                        Text(Self.folderLabel(settings.builtInTerminal.startDirectory))
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        if settings.builtInTerminal.startDirectory != nil {
                            Button("Use Home") { settings.builtInTerminal.startDirectory = nil }
                        }
                        Button("Choose…", action: chooseStartFolder)
                    }
                }
                VStack(alignment: .leading) {
                    Picker("Passwords", selection: $settings.tabPasswords) {
                        Text("Copy to clipboard").tag(TabPasswordMode.clipboard)
                        Text("Send on click").tag(TabPasswordMode.sendOnClick)
                        Text("Send automatically").tag(TabPasswordMode.sendAutomatically)
                    }
                    Text(Self.tabPasswordsHelp(settings.tabPasswords)).font(.callout).foregroundStyle(.secondary)
                }
                Picker("Option key types Alt", selection: $settings.builtInTerminal.optionAsAlt) {
                    Text("Automatically").tag(BuiltInTerminalSettings.OptionAsAlt.automatic)
                    Text("Both keys").tag(BuiltInTerminalSettings.OptionAsAlt.both)
                    Text("Left key").tag(BuiltInTerminalSettings.OptionAsAlt.left)
                    Text("Right key").tag(BuiltInTerminalSettings.OptionAsAlt.right)
                    Text("Never").tag(BuiltInTerminalSettings.OptionAsAlt.off)
                }
                Toggle("Copy selected text", isOn: $settings.builtInTerminal.copyOnSelect)
                Toggle("Hide the pointer while typing", isOn: $settings.builtInTerminal.hideMouseWhileTyping)
                VStack(alignment: .leading) {
                    Toggle("Ask before pasting several lines", isOn: $settings.builtInTerminal.pasteProtection)
                    Text("A shell runs each line it's given as a command.").font(.callout).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    Toggle("Show pasted images", isOn: $settings.builtInTerminal.showPastedImages)
                    Text("In a local shell, pasting an image pastes the path of a copy, which Claude Code reads as the image. Previews of a tab's pasted and dropped images show at the top right of its terminal.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    Stepper("Scrollback: \(settings.builtInTerminal.scrollback.formatted()) lines",
                            value: $settings.builtInTerminal.scrollback, in: 1_000...100_000, step: 1_000)
                    Text("Applies to new tabs.").font(.callout).foregroundStyle(.secondary)
                }
            } header: {
                Text("Built-in terminal")
            }
            Section {
                Toggle("Show tabs in the sidebar", isOn: $settings.tabsInSidebar)
            } header: {
                Text("Tabs")
            } footer: {
                Text("Lists the open tabs under Terminals in the sidebar, in place of the row across the top. Drag a heading in the sidebar to put its sections in your order.")
            }
            Section {
                Toggle("Notify me when an agent in another tab needs me", isOn: $settings.agentNotifications)
                VStack(alignment: .leading) {
                    Toggle("Go to its tab when I've stopped typing", isOn: $settings.agentSwitchesTab)
                    Text("Waits until nothing has been typed in xpnd for \(TerminalSessions.typingPause.components.seconds) seconds, so it never cuts in on a command.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } header: {
                Text("Agents")
            } footer: {
                Text("""
                    A tab running an agent (Claude Code, Codex and others, here or on a server) shows what it's doing, \
                    and the sidebar lists them all. For anything xpnd doesn't recognise, choose Watch This Tab from the tab's menu.
                    """)
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                List(settings.terminal.terminalBundleIDs, id: \.self, selection: $selection) { id in
                    VStack(alignment: .leading) {
                        Text(Self.appName(id) ?? id)
                        Text(id).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 150)
                HStack {
                    Button("Add App…", action: addApp)
                    Button("Remove", action: { settings.terminal.terminalBundleIDs.removeAll { selection.contains($0) } })
                        .disabled(selection.isEmpty)
                }
                if let addProblem { InlineMessage(addProblem) }
            } header: {
                Text("Terminal apps")
            } footer: {
                Text("When one of these is in front, connecting types the command into it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("SSH") {
                VStack(alignment: .leading) {
                    Toggle("Add a connect timeout and keepalive", isOn: $settings.sshConnectDefaults)
                    Text("ssh gives up after 15 seconds and checks a quiet session every 30. These override ~/.ssh/config, so turn this off if you set them there.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear(perform: save)
        .onAppear {
            switch settings.terminal.whenNoTerminal {
            case .preset(let preset, let newTab): mode = .preset(preset, newTab: newTab && preset.supportsTabs)
            case .builtIn: mode = .builtIn
            case .custom(let saved):
                mode = .custom
                template = saved
            }
        }
    }

    /// "Home", or the folder with the home folder shown as ~.
    static func folderLabel(_ path: String?) -> String {
        guard let path else { return "Home" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path == home ? "Home" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private func chooseStartFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.builtInTerminal.startDirectory.map { URL(filePath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.builtInTerminal.startDirectory = url.path
    }

    /// Empty counts as a problem, since it would run nothing but the command itself.
    private var templateProblem: String? {
        template.trimmingCharacters(in: .whitespaces).isEmpty
            ? "Enter a command, like tmux new-window {command}." : LaunchPlanner.templateProblem(template)
    }

    /// A template with a problem is never saved.
    private func save() {
        let action: NoTerminalAction
        switch mode {
        case .preset(let preset, let newTab): action = .preset(preset, newTab: newTab)
        case .builtIn: action = .builtIn
        case .custom:
            guard templateProblem == nil else { return }
            action = .custom(template: template)
        }
        if settings.terminal.whenNoTerminal != action { settings.terminal.whenNoTerminal = action }
    }

    private static func label(_ mode: Mode) -> String {
        switch mode {
        case .preset(let preset, let newTab): "\(preset.displayName), \(newTab ? "new tab" : "new window")"
        case .builtIn: "xpnd (built-in)"
        case .custom: "Custom command"
        }
    }

    private static func appName(_ bundleID: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map {
            FileManager.default.displayName(atPath: $0.path)
        }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        addProblem = nil
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier else {
                addProblem = "\(url.lastPathComponent) has no bundle ID, so xpnd can't recognize it."
                continue
            }
            if !settings.terminal.terminalBundleIDs.contains(id) { settings.terminal.terminalBundleIDs.append(id) }
        }
    }
}

extension TerminalSettingsView {
    static func tabPasswordsHelp(_ mode: TabPasswordMode) -> String {
        switch mode {
        case .clipboard: "The login and sudo passwords are copied for you to paste, and cleared after 30 seconds."
        case .sendOnClick: "The tab offers Send Password (⌘⇧P), which types it at a password prompt. Nothing is copied."
        case .sendAutomatically: "Typed in as soon as a password prompt shows, for 15 seconds after it's ready; then it waits for Send Password. Anything that prints a password prompt in those seconds gets it."
        }
    }
}
