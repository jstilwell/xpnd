import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Files drawer on SSH tabs, and which apps open which files. Saves at once.
struct FilesSettingsView: View {
    @Bindable var settings: AppSettings
    @State private var newExtension = ""

    var body: some View {
        Form {
            Section {
                Toggle("Show Files for SSH tabs", isOn: $settings.files.enabled)
                Toggle("Open the Files drawer when connecting", isOn: $settings.files.openOnConnect)
                    .disabled(!settings.files.enabled)
            } footer: {
                Text("Opening a server file downloads a private copy and opens it in an app.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Default editor") {
                    HStack {
                        AppLabel(bundleID: settings.files.defaultEditor, fallback: "Mac default")
                        if settings.files.defaultEditor != nil {
                            Button("Reset") { settings.files.defaultEditor = nil }
                        }
                        Button("Choose…") { if let id = Self.chooseApp() { settings.files.defaultEditor = id } }
                    }
                }
            } footer: {
                Text("Used for files with no rule below.").font(.callout).foregroundStyle(.secondary)
            }
            Section {
                if settings.files.rules.isEmpty {
                    Text("No rules yet. Add one below, or use “Always Open .ext Files With” in the Files drawer.")
                        .foregroundStyle(.secondary)
                }
                ForEach(settings.files.rules.keys.sorted(), id: \.self) { key in
                    LabeledContent(key.isEmpty ? "No extension" : ".\(key)") {
                        HStack {
                            AppLabel(bundleID: settings.files.rules[key], fallback: "Mac default")
                            Button("Change…") { if let id = Self.chooseApp() { settings.files.rules[key] = id } }
                                .accessibilityLabel("Change the app for \(key.isEmpty ? "files with no extension" : ".\(key) files")")
                            Button { settings.files.rules[key] = nil } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove rule for \(key.isEmpty ? "files with no extension" : ".\(key) files")")
                        }
                    }
                }
                HStack {
                    TextField("Extension", text: $newExtension, prompt: Text("conf"))
                        .labelsHidden()
                        .accessibilityLabel("Extension for a new rule")
                    Button("Add Rule…") {
                        guard let key = FilesSettings.ruleKey(typed: newExtension), let id = Self.chooseApp() else { return }
                        settings.files.rules[key] = id
                        newExtension = ""
                    }
                    .disabled(FilesSettings.ruleKey(typed: newExtension) == nil)
                }
            } header: {
                Text("Open by extension")
            } footer: {
                Text("An app that is no longer installed is marked missing, and its files open in the default editor.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// The bundle id of an app picked from /Applications, or nil.
    static func chooseApp() -> String? {
        chooseApps().first.flatMap { Bundle(url: $0)?.bundleIdentifier }
    }

    /// Apps picked from /Applications (one unless `several`); empty if cancelled.
    static func chooseApps(several: Bool = false, prompt: String? = nil) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = several
        if let prompt { panel.prompt = prompt }
        return panel.runModal() == .OK ? panel.urls : []
    }
}

/// An app's icon and name from its bundle id; "missing" when it isn't installed.
struct AppLabel: View {
    let bundleID: String?
    let fallback: String

    var body: some View {
        if let bundleID {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                HStack(spacing: 6) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                    Text(url.deletingPathExtension().lastPathComponent).lineLimit(1)
                }
            } else {
                Text("\(bundleID) (missing)").foregroundStyle(.red).lineLimit(1).truncationMode(.middle)
            }
        } else {
            Text(fallback).foregroundStyle(.secondary)
        }
    }
}
