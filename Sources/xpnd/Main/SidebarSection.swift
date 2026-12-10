import Foundation

/// The sidebar's sections, listed in their default order. The user drags a heading to reorder them
/// (`AppSettings.sidebarSections`); Terminals shows only with "Show tabs in the sidebar" on.
enum SidebarSection: String, CaseIterable, Sendable {
    case terminals, agents, connections, snippets

    var title: String {
        switch self {
        case .terminals: "Terminals"
        case .agents: "Agents"
        case .connections: "Connections"
        case .snippets: "Snippets"
        }
    }

    /// Carried by a heading's drag. No `SidebarItem` parses it, so a heading dropped on a row does nothing.
    var dragText: String { "xpnd-sidebar:section:" + rawValue }

    init?(dragText: String) {
        let prefix = "xpnd-sidebar:section:"
        guard dragText.hasPrefix(prefix) else { return nil }
        self.init(rawValue: String(dragText.dropFirst(prefix.count)))
    }

    /// A stored order made whole: names this version doesn't know and repeats are dropped, and a section the
    /// stored order lacks (a new one, or a hand edit) goes at the end.
    static func order(stored: [String]) -> [SidebarSection] {
        var order: [SidebarSection] = []
        for section in stored.compactMap(SidebarSection.init(rawValue:)) + allCases where !order.contains(section) {
            order.append(section)
        }
        return order
    }

    /// The order after a section is dropped on another's heading: it takes that one's place, and the ones between
    /// shift toward where it came from.
    static func moving(_ section: SidebarSection, onto target: SidebarSection, in order: [SidebarSection]) -> [SidebarSection] {
        guard section != target, let from = order.firstIndex(of: section), let to = order.firstIndex(of: target) else { return order }
        var order = order
        order.remove(at: from)
        order.insert(section, at: to)
        return order
    }
}
