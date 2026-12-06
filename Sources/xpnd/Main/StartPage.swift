import SwiftUI

/// Under the tab bar with no tabs open and nothing selected: a new local shell, and the launcher's favorites and
/// recent connections, one click each.
struct StartPage: View {
    let library: ConnectionLibrary
    let recents: [Connection.ID]
    let newTerminal: () -> Void
    let connect: (Connection.ID) -> Void

    var body: some View {
        let list = ConnectionFilter.shortlist(ConnectionFilter.entries(library), recents: recents)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Button(action: newTerminal) {
                    Label("New Terminal", systemImage: "terminal").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .help("A local shell (⌘T)")
                if !list.favorites.isEmpty { section("Favorites", list.favorites) }
                if !list.recent.isEmpty { section("Recent", list.recent) }
                if list.favorites.isEmpty && list.recent.isEmpty {
                    Text(library.allConnections.isEmpty
                         ? "Add a connection with + in the sidebar, and the ones you use show up here."
                         : "Connections you open, and those marked Favorite in their Details, show up here.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 420)
            .padding(40)
            .frame(maxWidth: .infinity)
        }
    }

    private func section(_ title: String, _ entries: [ConnectionEntry]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline).foregroundStyle(.secondary).padding(.bottom, 4)
            ForEach(entries, id: \.connection.id) { row($0) }
        }
    }

    private func row(_ entry: ConnectionEntry) -> some View {
        let name = EditorRules.displayName(entry.connection.name)
        return Button { connect(entry.connection.id) } label: {
            HStack(spacing: 8) {
                // The colour goes on the icon, as in the launcher: as text, yellow or green is unreadable.
                Image(systemName: entry.connection.type.symbol).frame(width: 16)
                    .foregroundStyle(entry.color?.ui ?? Color.primary)
                    .accessibilityHidden(true)
                Text(name).lineLimit(1)
                Spacer()
                Text(entry.pathText).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle())
        .help("Connect to \(name)")
        .accessibilityLabel("Connect to \(name)")
    }
}
