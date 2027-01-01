import SwiftUI

/// A shell tab's past agent sessions for the folder it's in, floating over the terminal's right edge: Continue
/// latest, a row per session that resumes it, and the trash. Typing stays with the shell: nothing here takes focus.
struct PastSessionsPanel: View {
    let session: TerminalSession
    let sessions: TerminalSessions
    @State private var selectedAgent: PastSessionAgent?
    @State private var clearing = false

    static let width = 280.0

    /// The agents with sessions in this folder, most recently used first.
    static func agents(in pastSessions: [PastSession]) -> [PastSessionAgent] {
        var seen: [PastSessionAgent] = []
        for item in pastSessions where !seen.contains(item.agent) {
            seen.append(item.agent)
        }
        return seen
    }

    private var presentAgents: [PastSessionAgent] { Self.agents(in: session.pastSessions) }

    private var activeAgent: PastSessionAgent {
        if let selectedAgent, presentAgents.contains(selectedAgent) { return selectedAgent }
        return presentAgents.first ?? .claude
    }

    private var shownSessions: [PastSession] {
        session.pastSessions.filter { $0.agent == activeAgent }
    }

    private var resumable: [PastSession] { shownSessions.filter { !$0.isOpen } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if presentAgents.count > 1 {
                agentPicker
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    continueLatest
                    ForEach(shownSessions) { row($0) }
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
        .onChange(of: session.pastSessionsFolder) { selectedAgent = nil }
        .confirmationDialog(Self.clearQuestion(count: resumable.count, folder: session.pastSessionsFolder ?? ""),
                            isPresented: $clearing) {
            Button("Move to Trash", role: .destructive) { sessions.trashAllPastSessions(for: activeAgent, in: session) }
        } message: {
            Text("\(activeAgent.displayName) won't offer them any more. You can put them back from the Trash.")
        }
    }

    static func clearQuestion(count: Int, folder: String) -> String {
        let name = TerminalSessions.folderName(URL(filePath: folder))
        return count == 1 ? "Move 1 session in \(name) to the Trash?" : "Move \(count) sessions in \(name) to the Trash?"
    }

    private var header: some View {
        HStack(spacing: 8) {
            if presentAgents.count == 1 {
                AgentIcon(agent: activeAgent.program)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(presentAgents.count > 1 ? "Past Sessions" : activeAgent.displayName).font(.headline)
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

    /// Switches between agents when the folder has sessions from more than one, without taking keyboard focus.
    private var agentPicker: some View {
        HStack(spacing: 4) {
            ForEach(presentAgents, id: \.self) { agent in
                let isSelected = agent == activeAgent
                let count = session.pastSessions.filter { $0.agent == agent }.count
                Button { selectedAgent = agent } label: {
                    HStack(spacing: 4) {
                        AgentIcon(agent: agent.program).scaleEffect(0.85)
                        Text(agent.displayName).font(.callout).lineLimit(1)
                        Text("\(count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4).padding(.horizontal, 4)
                    .background(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.2)) : AnyShapeStyle(.clear),
                                in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(HoverButtonStyle())
                .focusable(false)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }

    /// `--continue` picks the newest, which mustn't be one already open.
    private var continueLatest: some View {
        Button { sessions.resume(nil, agent: activeAgent, in: session) } label: {
            Label("Continue latest", systemImage: "play.fill")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6).padding(.horizontal, 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle())
        .focusable(false)
        .disabled(shownSessions.first?.isOpen ?? true)
        .help("Type \(activeAgent.continueCommand) in this tab")
    }

    private func row(_ past: PastSession) -> some View {
        HStack(spacing: 4) {
            Button { sessions.resume(past.id, agent: past.agent, in: session) } label: {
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
            .help(past.isOpen ? "Open now in a terminal" : "Type \(past.agent.resumeVerb) in this tab")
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
