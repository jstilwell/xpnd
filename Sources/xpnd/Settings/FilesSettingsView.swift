import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Files drawer on SSH tabs, and which apps open which files. Saves at once.
struct FilesSettingsView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Toggle("Show Files for SSH tabs", isOn: $settings.files.enabled)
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
                    Text("No rules yet. Use “Always Open .ext Files With” in the Files drawer to add one.")
                        .foregroundStyle(.secondary)
                }
                ForEach(settings.files.rules.keys.sorted(), id: \.self) { key in
                    LabeledContent(key.isEmpty ? "No extension" : ".\(key)") {
                        HStack {
                            AppLabel(bundleID: settings.files.rules[key], fallback: "Mac default")
                            Button { settings.files.rules[key] = nil } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove rule for \(key.isEmpty ? "files with no extension" : ".\(key) files")")
                        }
                    }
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
    private static func chooseApp() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }
}

/// An app's icon and name from its bundle id; "missing" when it isn't installed.
private struct AppLabel: View {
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
