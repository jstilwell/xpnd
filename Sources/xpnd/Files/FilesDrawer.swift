import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension TerminalSession {
    /// Whether the tab offers its Files drawer: an ssh login is up, or the drawer is already shown (so it can be hidden).
    var offersFiles: Bool { AppSettings.shared.files.enabled && (filesShown || filesConnectionID != nil) }
}

/// The Files drawer beside a tab's terminal: the server's folders over the tab's own login, and files opened from
/// them in the user's editor.
struct FilesDrawer: View {
    let session: TerminalSession
    let fileSessions: FileSessions
    let editing: RemoteEditing
    let connectionName: (Connection.ID) -> String

    var body: some View {
        // Polled: a login's end shows only in its socket, which nothing observes.
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let connectionID = session.filesConnectionID
            let socket = connectionID == nil ? nil : session.host.uploadSocket
            Group {
                if let connectionID, let socket, let model = session.files, session.filesSocket == socket {
                    FilesList(model: model, session: session, connectionID: connectionID, connectionName: connectionName(connectionID),
                              editing: editing)
                } else if socket == nil {
                    ContentUnavailableView("Not Connected", systemImage: "folder.badge.questionmark",
                                           description: Text("Files show while this tab's ssh is up."))
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .task(id: socket) { if socket != nil { _ = fileSessions.drawer(for: session) } }
        }
        .background(.background)
    }
}

/// An app that opens a file type, for Open With.
private struct AppChoice: Identifiable {
    let id: String
    let name: String
}

private struct FilesList: View {
    let model: FilesDrawerModel
    let session: TerminalSession
    let connectionID: Connection.ID
    let connectionName: String
    let editing: RemoteEditing
    @State private var typedPath = ""
    @State private var selection: Set<FilesDrawerModel.Row.ID> = []

    private var window: NSWindow? { session.host.view.window }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let problem = model.problem {
                InlineMessage(problem)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                Divider()
            }
            list
        }
        .onAppear { typedPath = model.path }
        // Not initially: until `start` lands, the path is a placeholder "/".
        .onChange(of: model.path) {
            typedPath = model.path
            session.lastFilesFolder = model.path
        }
    }

    private var header: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                TextField("Folder", text: $typedPath)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await model.go(typed: typedPath) } }
                    .accessibilityLabel("Folder on the server")
                if model.loading { ProgressView().controlSize(.small) }
            }
            HStack(spacing: 2) {
                iconButton("arrow.up", "Enclosing Folder") { await model.up() }
                    .disabled(model.path == "/")
                iconButton("terminal", "Go to the Shell's Folder") { await model.goToShellFolder() }
                iconButton("arrow.clockwise", "Refresh") { await model.refresh() }
                Spacer()
                Toggle("As root", isOn: Binding(get: { model.asRoot }, set: { on in Task { await model.setRoot(on) } }))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .help("Browse as root, through sudo on the server")
                    .accessibilityLabel("Browse as root")
            }
        }
        .padding(8)
    }

    private func iconButton(_ symbol: String, _ label: String, _ action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: { Image(systemName: symbol).frame(width: 24, height: 22) }
            .buttonStyle(HoverButtonStyle())
            .help(label)
            .accessibilityLabel(label)
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(model.rows) { row in
                FileRow(row: row) { Task { await model.toggle(row) } }
                    .tag(row.id)
                    .dropDestination(for: URL.self) { urls, _ in
                        upload(urls, into: folder(for: row))
                        return true
                    }
            }
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: FilesDrawerModel.Row.ID.self) { ids in
            menu(ids.count == 1 ? model.rows.first { $0.id == ids.first } : nil)
        } primaryAction: { ids in
            if ids.count == 1, let row = model.rows.first(where: { $0.id == ids.first }) { activate(row) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            upload(urls, into: model.path)
            return true
        }
    }

    @ViewBuilder private func menu(_ row: FilesDrawerModel.Row?) -> some View {
        if let row {
            Button("Open") { activate(row) }.disabled(!row.isUsable || !(row.entry.attributes.isDirectory || row.entry.attributes.isFile))
            if !row.entry.attributes.isDirectory, row.entry.attributes.isFile {
                let apps = Self.apps(for: row.entry.name)
                let key = FilesSettings.ruleKey(for: row.entry.name)
                Menu("Open With") {
                    ForEach(apps) { app in Button(app.name) { open(row, editor: app.id) } }
                    Divider()
                    Button("Other…") { if let id = FilesSettingsView.chooseApp() { open(row, editor: id) } }
                }
                .disabled(!row.isUsable)
                Menu(key.isEmpty ? "Always Open Files with No Extension With" : "Always Open “.\(key)” Files With") {
                    ForEach(apps) { app in Button(app.name) { always(row, key: key, editor: app.id) } }
                    Divider()
                    Button("Other…") { if let id = FilesSettingsView.chooseApp() { always(row, key: key, editor: id) } }
                }
                .disabled(!row.isUsable)
                Button("Download…") { download(row) }.disabled(!row.isUsable)
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(row.path, forType: .string)
            }
            Divider()
            Button("Rename…") { rename(row) }.disabled(!row.isUsable)
            Button("Delete…") { delete(row) }.disabled(!row.isUsable)
            Divider()
        }
        Button("New Folder…") { newFolder(in: folder(for: row)) }
        Button("Upload Files Here…") { chooseUploads(into: folder(for: row)) }
        Button("Refresh") { Task { await model.refresh() } }
    }

    // MARK: Actions

    /// Double-click or Return: a folder is entered, a file opened in its app.
    private func activate(_ row: FilesDrawerModel.Row) {
        guard row.isUsable else { return }
        if row.entry.attributes.isDirectory {
            Task { await model.go(to: row.path) }
        } else if row.entry.attributes.isFile {
            open(row, editor: AppSettings.shared.files.editor(for: row.entry.name))
        }
    }

    private func open(_ row: FilesDrawerModel.Row, editor: String?) {
        guard row.isUsable, let socket = session.filesSocket else { return }
        let asRoot = model.asRoot
        Task {
            if FilesDrawerModel.needsSizeWarning(row.entry.attributes) {
                let alert = NSAlert()
                let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: row.entry.attributes.size ?? 0), countStyle: .file)
                alert.messageText = "“\(row.entry.name)” is \(size)."
                alert.informativeText = "It's downloaded in full before it opens."
                alert.addButton(withTitle: "Open")
                alert.addButton(withTitle: "Cancel")
                guard await ask(alert, in: window) == .alertFirstButtonReturn else { return }
            }
            do throws(SFTPError) {
                try await editing.open(row.path, over: socket, connectionID: connectionID, connectionName: connectionName, asRoot: asRoot, editor: editor)
            } catch {
                model.problem = FilesDrawerModel.text(error, missing: "That file is gone.")
            }
        }
    }

    private func always(_ row: FilesDrawerModel.Row, key: String, editor: String) {
        AppSettings.shared.files.rules[key] = editor
        open(row, editor: editor)
    }

    private func download(_ row: FilesDrawerModel.Row) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = row.entry.name
        Task {
            let response = if let window { await panel.beginSheetModal(for: window) } else { panel.runModal() }
            guard response == .OK, let url = panel.url else { return }
            await model.download(row, to: url)
        }
    }

    private func rename(_ row: FilesDrawerModel.Row) {
        Task {
            guard let name = await askName("Rename “\(row.entry.name)”", initial: row.entry.name, button: "Rename"),
                  name != row.entry.name else { return }
            await model.rename(row, to: name)
        }
    }

    private func delete(_ row: FilesDrawerModel.Row) {
        let alert = NSAlert()
        alert.messageText = "Delete “\(row.entry.name)”?"
        alert.informativeText = "It's deleted on \(connectionName). This can't be undone."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        Task {
            guard await ask(alert, in: window) == .alertFirstButtonReturn else { return }
            await model.delete(row)
        }
    }

    private func newFolder(in folder: String) {
        Task {
            guard let name = await askName("New folder in \(folder)", initial: "untitled folder", button: "Create") else { return }
            await model.newFolder(named: name, in: folder)
        }
    }

    private func chooseUploads(into folder: String) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Upload"
        panel.message = "Upload to \(folder) on \(connectionName)"
        Task {
            let response = if let window { await panel.beginSheetModal(for: window) } else { panel.runModal() }
            guard response == .OK else { return }
            await model.upload(panel.urls, into: folder, replace: askReplace)
        }
    }

    private func upload(_ urls: [URL], into folder: String) {
        guard !urls.isEmpty else { return }
        Task { await model.upload(urls, into: folder, replace: askReplace) }
    }

    /// "Replace “name” on web1?" with Skip (the default), Replace, and Replace All while more files follow.
    private func askReplace(_ name: String, more: Bool) async -> FilesDrawerModel.ReplaceChoice {
        let alert = NSAlert()
        alert.messageText = "Replace “\(name)” on \(connectionName)?"
        alert.informativeText = "A file with that name is already there. Replacing it overwrites its contents."
        alert.addButton(withTitle: "Skip")
        alert.addButton(withTitle: "Replace").hasDestructiveAction = true
        if more { alert.addButton(withTitle: "Replace All").hasDestructiveAction = true }
        return switch await ask(alert, in: window) {
        case .alertSecondButtonReturn: .replace
        case .alertThirdButtonReturn: .replaceAll
        default: .skip
        }
    }

    /// Where New Folder, an upload or a drop on `row` goes: into a folder row, else beside the row's file.
    private func folder(for row: FilesDrawerModel.Row?) -> String {
        guard let row else { return model.path }
        if row.isUsable, row.entry.attributes.isDirectory { return row.path }
        return FilesDrawerModel.parent(of: row.path)
    }

    private func askName(_ message: String, initial: String, button: String) async -> String? {
        let alert = NSAlert()
        alert.messageText = message
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard await ask(alert, in: window) == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    /// The Mac's apps for the file's type (from its extension; plain text without one), once each, by name.
    private static func apps(for name: String) -> [AppChoice] {
        let ext = (name as NSString).pathExtension
        let type = ext.isEmpty ? UTType.plainText : UTType(filenameExtension: ext) ?? .data
        var seen = Set<String>()
        return NSWorkspace.shared.urlsForApplications(toOpen: type).compactMap { url -> AppChoice? in
            guard let id = Bundle(url: url)?.bundleIdentifier, seen.insert(id).inserted else { return nil }
            return AppChoice(id: id, name: url.deletingPathExtension().lastPathComponent)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

private struct FileRow: View {
    let row: FilesDrawerModel.Row
    let toggle: () -> Void

    var body: some View {
        let isFolder = row.entry.attributes.isDirectory
        HStack(spacing: 4) {
            Color.clear.frame(width: CGFloat(row.depth) * 14, height: 1)
            if isFolder {
                Button(action: toggle) {
                    Image(systemName: row.expanded ? "chevron.down" : "chevron.right").font(.caption).frame(width: 12)
                }
                .buttonStyle(.plain)
                .disabled(!row.isUsable)
            } else {
                Color.clear.frame(width: 12, height: 1)
            }
            Image(systemName: isFolder ? "folder" : "doc").foregroundStyle(isFolder ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            Text(row.entry.name).lineLimit(1).truncationMode(.middle)
            if row.entry.attributes.isSymlink {
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
            }
        }
        // Hidden files, and names that can't be sent back, are dimmed.
        .opacity(row.entry.name.hasPrefix(".") || !row.isUsable ? 0.5 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.entry.name), \(kind)")
        .accessibilityAction(named: row.expanded ? "Collapse" : "Expand") { if isFolder { toggle() } }
    }

    private var kind: String {
        let isFolder = row.entry.attributes.isDirectory
        return switch (isFolder, row.entry.attributes.isSymlink) {
        case (true, true): "link to a folder"
        case (true, false): row.expanded ? "folder, expanded" : "folder"
        case (false, true): "link to a file"
        case (false, false): "file"
        }
    }
}

/// An alert as a sheet on `window` when it shows, else on its own.
@MainActor func ask(_ alert: NSAlert, in window: NSWindow?) async -> NSApplication.ModalResponse {
    guard let window, window.isVisible else { return alert.runModal() }
    return await alert.beginSheetModal(for: window)
}

/// "Some edits haven't reached web1. Close anyway?" with Close / Cancel, as a sheet on `window` when there is one.
@MainActor func confirmUnsentEdits(on servers: [String], in window: NSWindow?, then close: @escaping @MainActor () -> Void) {
    let alert = NSAlert()
    alert.messageText = "Some edits haven't reached \(ListFormatter.localizedString(byJoining: servers)). Close anyway?"
    alert.informativeText = "Your copies stay on this Mac for a week."
    alert.addButton(withTitle: "Close").hasDestructiveAction = true
    alert.addButton(withTitle: "Cancel")
    guard let window else {
        if alert.runModal() == .alertFirstButtonReturn { close() }
        return
    }
    alert.beginSheetModal(for: window) { response in
        if response == .alertFirstButtonReturn { close() }
    }
}
