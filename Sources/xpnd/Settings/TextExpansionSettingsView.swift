import SwiftUI

/// How typed keywords match and expand, and the apps where they don't. Saves at once.
struct TextExpansionSettingsView: View {
    @Bindable var settings: AppSettings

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
                SoundPicker(title: "Sound", sound: $settings.expansionSound)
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
}
