import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// The sidebar's sections, listed in their default order. The user drags a heading to reorder them
/// (`AppSettings.sidebarSections`); Terminals shows only with "Show tabs in the sidebar" on.
enum SidebarSection: String, CaseIterable, Sendable, Codable, Transferable {
    case terminals, agents, connections, snippets

    var title: String {
        switch self {
        case .terminals: "Terminals"
        case .agents: "Agents"
        case .connections: "Connections"
        case .snippets: "Snippets"
        }
    }

    /// A heading's drag is not text, as a row's is: the rows' lists take text between any two rows, so a heading
    /// dragged as text was offered a place among the snippets, and dropping it there crashed inside SwiftUI's list.
    /// As its own type it is offered only another heading (a probe: accepted on headings, nowhere between rows).
    // shortcut: borrows the JSON type so none needs declaring in Info.plist; declare one if a JSON drop ever means something here
    static var transferRepresentation: some TransferRepresentation { CodableRepresentation(contentType: .json) }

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
