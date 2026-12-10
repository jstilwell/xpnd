import AppKit
import SwiftUI

/// An agent's state as the tab bar and the sidebar's Agents list draw it, after the agent's name: moving dots while
/// it works, an orange dot when it waits for the user, nothing when it's idle (its icon is there either way).
struct AgentGlyph: View {
    let state: AgentWatch.State

    var body: some View {
        switch state {
        case .working:
            Image(systemName: "ellipsis")
                .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating)
                .foregroundStyle(.secondary)
                .accessibilityLabel(Self.text(state))
        case .needsYou:
            Image(systemName: "circle.fill").font(.system(size: 9)).foregroundStyle(.orange)
                .accessibilityLabel(Self.text(state))
        case .idle:
            Color.clear.accessibilityHidden(true)
        }
    }

    static func text(_ state: AgentWatch.State) -> String {
        switch state {
        case .working: "working"
        case .needsYou: "needs you"
        case .idle: "idle"
        }
    }
}

/// The icon before an agent's folder, in its tab and its Agents row: the icon of the agent's own Mac app when it's
/// installed (Claude's, for Claude Code), else a sparkle; an eye for a tab that is only watched.
struct AgentIcon: View {
    /// nil for a watched tab.
    let agent: String?
    /// The symbol's colour: the connection's, as a tab's icon has.
    var color: Color = .secondary

    var body: some View {
        if let image = agent.flatMap(Self.appIcon) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: 16, height: 16)
                .accessibilityLabel(agent ?? "")
        } else {
            Image(systemName: agent == nil ? "eye" : "sparkle").foregroundStyle(color)
                .accessibilityLabel(agent ?? "Watched")
        }
    }

    /// Looked up once per agent, found or not: this is read on every redraw of the tab bar.
    @MainActor private static var icons: [String: NSImage?] = [:]

    @MainActor private static func appIcon(for agent: String) -> NSImage? {
        if let known = icons[agent] { return known }
        let app = AgentWatch.apps[agent].flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        // An absolute path: a relative one gets a blank document's icon.
        let icon = app.map { NSWorkspace.shared.icon(forFile: $0.path) }
        icons[agent] = .some(icon)
        return icon
    }
}
