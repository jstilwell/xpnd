import CoreTransferable
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import xpnd

@Suite struct SidebarSectionTests {
    @Test func theDefaultOrderIsTerminalsAgentsConnectionsSnippets() {
        #expect(SidebarSection.order(stored: []) == [.terminals, .agents, .connections, .snippets])
    }

    @Test func aStoredOrderIsMadeWhole() {
        // An unknown name and a repeat are dropped; what's missing goes at the end.
        #expect(SidebarSection.order(stored: ["snippets", "bogus", "snippets", "agents"]) == [.snippets, .agents, .terminals, .connections])
        #expect(SidebarSection.order(stored: ["snippets", "connections", "agents", "terminals"]) == [.snippets, .connections, .agents, .terminals])
    }

    @Test func aDroppedSectionTakesTheTargetsPlace() {
        let order: [SidebarSection] = [.terminals, .agents, .connections, .snippets]
        #expect(SidebarSection.moving(.terminals, onto: .connections, in: order) == [.agents, .connections, .terminals, .snippets])
        #expect(SidebarSection.moving(.snippets, onto: .agents, in: order) == [.terminals, .snippets, .agents, .connections])
        // To the very end and the very start.
        #expect(SidebarSection.moving(.terminals, onto: .snippets, in: order) == [.agents, .connections, .snippets, .terminals])
        #expect(SidebarSection.moving(.snippets, onto: .terminals, in: order) == [.snippets, .terminals, .agents, .connections])
        #expect(SidebarSection.moving(.agents, onto: .agents, in: order) == order)
    }

    /// A heading's drag must not be text: the rows' lists take text between rows, and a heading dropped there crashed.
    @Test func aHeadingsDragIsNotText() async throws {
        // Reading a Transferable's types needs macOS 15.2; xpnd builds for 14.
        guard #available(macOS 15.2, *) else { return }
        let types = SidebarSection.agents.exportedContentTypes()
        #expect(types == [.json])
        #expect(!types.contains { $0.conforms(to: .plainText) })
        let data = try await SidebarSection.agents.exported(as: .json)
        #expect(try JSONDecoder().decode(SidebarSection.self, from: data) == .agents)
    }
}
