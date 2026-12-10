import SwiftUI

/// An agent's state as the tab bar and the sidebar's Agents list draw it: moving dots while it works, an orange dot
/// when it waits for the user, a sparkle when it's idle.
struct AgentGlyph: View {
    let state: AgentWatch.State
    /// The idle sparkle's colour: the connection's, as its tab icon has.
    var color: Color = .secondary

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
            Image(systemName: "sparkle").foregroundStyle(color).accessibilityLabel(Self.text(state))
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
