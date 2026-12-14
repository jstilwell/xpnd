import AppKit
import Testing
@testable import xpnd

@MainActor struct EditingRulesTests {
    private let web = Connection(name: "web", host: "web.example")
    private let db = Connection(name: "db", host: "db.example")
    private var inner: ConnectionFolder { ConnectionFolder(name: "inner", connections: [db]) }

    /// prod: web, inner: db
    private func library(_ change: (inout ConnectionFolder) -> Void = { _ in }) -> ConnectionLibrary {
        var prod = ConnectionFolder(name: "prod", connections: [web], folders: [inner])
        change(&prod)
        return ConnectionLibrary(folders: [prod, ConnectionFolder(name: "empty")])
    }

    private let snippets = SnippetLibrary(groups: [
        SnippetGroup(name: "Work", snippets: [Snippet(name: "Sig", keyword: ";sig", text: "Regards")]),
        SnippetGroup(name: "Spare", snippets: []),
    ])

    // MARK: Showing a selection the tree hides

    @Test func aSelectedConnectionOpensEveryFolderAboveIt() {
        let library = library()
        let prod = library.folders[0], inner = prod.folders[0]
        #expect(EditorRules.foldersToOpen(for: .connection(db.id), in: library) == [prod.id, inner.id])
        #expect(EditorRules.foldersToOpen(for: .connection(web.id), in: library) == [prod.id])
    }

    @Test func aSelectedFolderOpensItsAncestorsButNotItself() {
        let library = library()
        let prod = library.folders[0], inner = prod.folders[0]
        #expect(EditorRules.foldersToOpen(for: .folder(inner.id), in: library) == [prod.id])
        #expect(EditorRules.foldersToOpen(for: .folder(prod.id), in: library).isEmpty)
    }

    @Test func nothingElseOpensAFolder() {
        let library = library()
        #expect(EditorRules.foldersToOpen(for: nil, in: library).isEmpty)
        #expect(EditorRules.foldersToOpen(for: .snippet(UUID()), in: library).isEmpty)
        #expect(EditorRules.foldersToOpen(for: .connection(UUID()), in: library).isEmpty)
    }

    // MARK: Asking before a delete

    private func question(_ item: SidebarItem, in library: ConnectionLibrary) -> (title: String, message: String)? {
        EditorRules.deleteQuestion(for: item, connections: library, snippets: snippets)
    }

    /// Undo puts one back, so only a folder or group with things in it asks.
    @Test func deletingAConnectionOrSnippetDoesntAsk() {
        #expect(question(.connection(web.id), in: library()) == nil)
        #expect(question(.snippet(snippets.groups[0].snippets[0].id), in: library()) == nil)
    }

    /// The sidebar shows a nameless item as "Untitled", so the question does too, not "Delete “”?".
    @Test func deletingANamelessItemAsksAboutUntitled() {
        let library = library { $0.name = "" }
        #expect(question(.folder(library.folders[0].id), in: library)?.title == "Delete “Untitled” and everything in it?")
    }

    @Test func deletingAFolderAsksOnlyWhenItHoldsSomething() {
        let library = library()
        let q = question(.folder(library.folders[0].id), in: library)
        #expect(q?.title == "Delete “prod” and everything in it?")
        #expect(q?.message == "2 connections and 1 folder. You can undo this.")
        #expect(question(.folder(library.folders[1].id), in: library) == nil)
    }

    @Test func deletingAGroupAsksOnlyWhenItHoldsSomething() {
        let library = library()
        let work = question(.snippetGroup(snippets.groups[0].id), in: library)
        #expect(work?.title == "Delete “Work” and its 1 snippet?")
        #expect(work?.message == "You can undo this.")
        #expect(question(.snippetGroup(snippets.groups[1].id), in: library) == nil)
    }

    /// Connections elsewhere that jump through it would fail at connect time, with only ⌘Z to bring it back.
    @Test func deletingAJumpHostOthersUseAsks() {
        var library = library()
        let jumper = Connection(name: "app", host: "app.example", jumpHost: .connection(web.id))
        library.folders[1].connections = [jumper]
        let q = question(.connection(web.id), in: library)
        #expect(q?.title == "Delete “web”?")
        #expect(q?.message == "It's the jump host of 1 connection, which won't connect without it. You can undo this.")
        #expect(question(.folder(library.folders[0].id), in: library)?.message
            == "2 connections and 1 folder. 1 connection outside it jumps through one of them, and won't connect without it. You can undo this.")
        // Deleted along with it: nothing is left to break.
        library.folders[0].connections.append(jumper)
        library.folders[1].connections = []
        #expect(question(.folder(library.folders[0].id), in: library)?.message == "3 connections and 1 folder. You can undo this.")
        #expect(question(.connection(jumper.id), in: library) == nil)
    }

    @Test func somethingAlreadyGoneHasNoQuestion() {
        #expect(question(.connection(UUID()), in: library()) == nil)
        #expect(question(.snippet(UUID()), in: library()) == nil)
    }

    // MARK: Where New Snippet goes

    @Test func snippetTargetIsTheSelectionsGroupElseTheFirst() {
        let groups = snippets.groups
        let sig = groups[0].snippets[0].id
        #expect(EditorRules.snippetTarget(for: .snippet(sig), in: snippets) == groups[0].id)
        #expect(EditorRules.snippetTarget(for: .snippetGroup(groups[1].id), in: snippets) == groups[1].id)
        #expect(EditorRules.snippetTarget(for: .connection(UUID()), in: snippets) == groups[0].id)
        #expect(EditorRules.snippetTarget(for: nil, in: .empty) == nil)
    }

    @Test func concealedClipboardIsRefused() {
        #expect(EditorRules.clipboardSnippetText(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], string: "pw")
            == .failure(.concealed))
        #expect(EditorRules.clipboardSnippetText(types: [SecretClipboard.secretTypePrefix + ".x"], string: "pw") == .failure(.concealed))
    }

    @Test func noTextIsRefused() {
        #expect(EditorRules.clipboardSnippetText(types: ["public.png"], string: nil) == .failure(.noText))
        #expect(EditorRules.clipboardSnippetText(types: ["public.utf8-plain-text"], string: "") == .failure(.noText))
    }

    @Test func clipboardTextBecomesTheSnippet() {
        #expect(EditorRules.clipboardSnippetText(types: ["public.utf8-plain-text"], string: "Hi #{x}") == .success("Hi #{x}"))
        #expect(ClipboardRefusal.concealed.message == "The clipboard holds a password, so xpnd didn't make a snippet from it.")
        #expect(ClipboardRefusal.noText.message == "The clipboard has no text to make a snippet from.")
    }
}
