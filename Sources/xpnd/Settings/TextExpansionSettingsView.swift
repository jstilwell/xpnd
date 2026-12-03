import SwiftUI
import UniformTypeIdentifiers

/// How typed keywords match and expand, and the apps where they don't. Saves at once.
struct TextExpansionSettingsView: View {
    @Bindable var settings: AppSettings
    /// Held so a preview plays to the end.
    @State private var preview: NSSound?

    var body: some View {
        Form {
            Section {
                Toggle("Expand keywords", isOn: $settings.expansionEnabled)
                Picker("Matching", selection: $settings.defaultMatching) {
                    Text("Loose").tag(MatchingMode.loose)
                    Text("Strict").tag(MatchingMode.strict)
                }
                .disabled(!settings.expansionEnabled)
            } footer: {
                Text(settings.defaultMatching == .loose
                     ? "A keyword expands as soon as it's typed, even right after other text. A snippet's own Matching setting overrides this."
                     : "A keyword expands when it's typed on its own and followed by a space or punctuation. A snippet's own Matching setting overrides this.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Type snippets as keystrokes", isOn: $settings.typesKeystrokes)
            } footer: {
                Text("Slower than pasting. Remote-desktop and VM apps are always typed.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Picker("Sound", selection: $settings.expansionSound) {
                    Text("None").tag(ExpansionSound.none)
                    Divider()
                    ForEach(ExpansionSound.systemNames, id: \.self) { Text($0).tag(ExpansionSound.system($0)) }
                    if case .file(let path) = settings.expansionSound {
                        Divider()
                        Text(FileManager.default.fileExists(atPath: path)
                             ? URL(fileURLWithPath: path).lastPathComponent
                             : "\(URL(fileURLWithPath: path).lastPathComponent) (missing)")
                            .tag(settings.expansionSound)
                    }
                }
                .onChange(of: settings.expansionSound) { play() }
                HStack {
                    Spacer()
                    Button("Choose File…", action: chooseFile)
                    Button("Play", action: play).disabled(settings.expansionSound == .none)
                }
            } footer: {
                Text("Plays when a snippet expands, typed or picked. A custom sound plays from where it is, so moving or deleting the file silences it.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Shortcuts") {
                LabeledContent("Snippet picker") {
                    ShortcutRecorder(shortcut: $settings.pickerShortcut)
                }
            }
            Section {
                if settings.excludedApps.isEmpty {
                    Text("None").foregroundStyle(.secondary)
                }
                ForEach(settings.excludedApps, id: \.self) { id in
                    HStack {
                        AppLabel(bundleID: id, fallback: id)
                        Spacer()
                        Button { settings.excludedApps.removeAll { $0 == id } } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \(id) from excluded apps")
                    }
                }
                Button("Add App…") {
                    if let id = FilesSettingsView.chooseApp(), !settings.excludedApps.contains(id) {
                        settings.excludedApps.append(id)
                    }
                }
            } header: {
                Text("Excluded apps")
            } footer: {
                Text("Typed keywords and connection strings do nothing in these apps. The snippet picker still works.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func play() {
        preview?.stop()
        preview = settings.expansionSound.sound
        preview?.play()
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // A file macOS can't play would save a silent setting.
        guard ExpansionSound.file(url.path).sound != nil else { return NSSound.beep() }
        settings.expansionSound = .file(url.path)
    }
}
