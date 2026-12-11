import SwiftUI

/// A shell tab's past Claude Code sessions for the folder it's in, floating over the terminal's right edge: Continue
/// latest, a row per session that resumes it, and the trash. Typing stays with the shell: nothing here takes focus.
struct PastSessionsPanel: View {
    let session: TerminalSession
    let sessions: TerminalSessions
    @State private var clearing = false

    static let width = 280.0

    private var resumable: [PastSession] { session.pastSessions.filter { !$0.isOpen } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    continueLatest
                    ForEach(session.pastSessions) { row($0) }
                }
                .padding(6)
            }
            if !resumable.isEmpty {
                Divider()
                Button("Clear All…") { clearing = true }
                    .buttonStyle(.borderless)
                    .focusable(false)
                    .padding(10)
            }
        }
        .confirmationDialog(Self.clearQuestion(count: resumable.count, folder: session.pastSessionsFolder ?? ""),
                            isPresented: $clearing) {
            Button("Move to Trash", role: .destructive) { sessions.trashAllPastSessions(in: session) }
        } message: {
            Text("Claude Code won't offer them any more. You can put them back from the Trash.")
        }
    }

    static func clearQuestion(count: Int, folder: String) -> String {
        let name = TerminalSessions.folderName(URL(filePath: folder))
        return count == 1 ? "Move 1 session in \(name) to the Trash?" : "Move \(count) sessions in \(name) to the Trash?"
    }

    private var header: some View {
        HStack(spacing: 8) {
            AgentIcon(agent: "claude")
            VStack(alignment: .leading, spacing: 0) {
                Text("Claude Code").font(.headline)
                Text(session.pastSessionsFolder.map { TerminalSessions.folderName(URL(filePath: $0)) } ?? "")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button { sessions.showPastSessions(false, in: session) } label: {
                Image(systemName: "xmark").padding(4).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .focusable(false)
            .help("Hide Past Sessions")
            .accessibilityLabel("Hide Past Sessions")
        }
        .padding(10)
    }

    /// `claude --continue` picks the newest, which mustn't be one already open.
    private var continueLatest: some View {
        Button { sessions.resume(nil, in: session) } label: {
            Label("Continue latest", systemImage: "play.fill")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6).padding(.horizontal, 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle())
        .focusable(false)
        .disabled(session.pastSessions.first?.isOpen ?? true)
        .help("Type claude --continue in this tab")
    }

    private func row(_ past: PastSession) -> some View {
        HStack(spacing: 4) {
            Button { sessions.resume(past.id, in: session) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(past.title ?? "Untitled session").lineLimit(2)
                        .foregroundStyle(past.title == nil ? .secondary : .primary)
                    Text(past.modified, format: .relative(presentation: .named))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6).padding(.horizontal, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(HoverButtonStyle())
            .focusable(false)
            .disabled(past.isOpen)
            .help(past.isOpen ? "Open now in a terminal" : "Type claude --resume in this tab")
            if past.isOpen {
                Text("Open").font(.caption).foregroundStyle(.secondary).padding(.trailing, 8)
            } else {
                Button { sessions.trashPastSession(past.id, in: session) } label: {
                    Image(systemName: "trash").padding(6).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .focusable(false)
                .help("Move to Trash")
                .accessibilityLabel("Move \(past.title ?? "untitled session") to Trash")
            }
        }
    }
}
