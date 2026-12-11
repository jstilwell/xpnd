import Testing
@testable import xpnd

private func snippets(_ list: Snippet...) -> SnippetLibrary {
    SnippetLibrary(groups: [SnippetGroup(name: "Work", snippets: list)])
}

@Suite struct KeywordNamespaceTests {
    let signature = Snippet(name: "Signature", keyword: ";sig", text: "Jesse")
    let aws = Connection(name: "aws", host: "aws.example.com", activation: ";aws")
    var dev: ConnectionFolder { ConnectionFolder(id: Self.devID, name: "dev", connections: [aws]) }
    static let devID = ConnectionFolder.ID()

    @Test func derivedActivationEdgeCases() {
        #expect(ConnectionFolder.derivedActivation(for: "My Servers") == ";myservers")
        #expect(ConnectionFolder.derivedActivation(for: "Prod 🚀") == ";prod🚀")
        #expect(ConnectionFolder.derivedActivation(for: " \t") == "")

        // The same name in two branches: the first in tree order keeps the derived string.
        let devWeb = ConnectionFolder(name: "web"), prodWeb = ConnectionFolder(name: "web")
        let tree = ConnectionLibrary(folders: [
            ConnectionFolder(name: "dev", folders: [devWeb]),
            ConnectionFolder(name: "prod", folders: [prodWeb]),
        ])
        let namespace = KeywordNamespace(snippets: .empty, connections: tree)
        #expect(namespace.effectiveActivation(ofFolder: devWeb.id) == (";web", nil))
        #expect(namespace.effectiveActivation(ofFolder: prodWeb.id) == (nil, "“;web” is already used by folder “web”"))

        // Snippet keywords, connection strings and custom folder strings all beat a derived string.
        let devSnippet = Snippet(name: "Dev notes", keyword: ";dev", text: "x")
        let dev = ConnectionFolder(name: "dev")
        let withSnippet = KeywordNamespace(snippets: snippets(devSnippet), connections: ConnectionLibrary(folders: [dev]))
        #expect(withSnippet.effectiveActivation(ofFolder: dev.id) == (nil, "“;dev” is already used by “Dev notes”"))

        let prod = ConnectionFolder(name: "prod", connections: [Connection(name: "aws", host: "h", activation: ";prod")])
        let byConnection = KeywordNamespace(snippets: .empty, connections: ConnectionLibrary(folders: [prod]))
        #expect(byConnection.effectiveActivation(ofFolder: prod.id) == (nil, "“;prod” is already used by connection “aws”"))

        let later = ConnectionFolder(name: "web"), custom = ConnectionFolder(name: "site", activation: ";web")
        let byCustom = KeywordNamespace(snippets: .empty, connections: ConnectionLibrary(folders: [later, custom]))
        #expect(byCustom.effectiveActivation(ofFolder: later.id) == (nil, "“;web” is already used by folder “site”"))
        #expect(byCustom.effectiveActivation(ofFolder: custom.id) == (";web", nil))

        let none = ConnectionFolder(name: "quiet", activation: "")
        let withNone = KeywordNamespace(snippets: .empty, connections: ConnectionLibrary(folders: [none]))
        #expect(withNone.effectiveActivation(ofFolder: none.id) == (nil, nil))
    }

    /// ";dev" would fire before ";devops" could be finished, so the derived string gives way.
    @Test func derivedYieldsToLongerSnippetKeyword() {
        let devops = Snippet(name: "Devops", keyword: ";devops", text: "x")
        let folder = ConnectionFolder(name: "dev"), custom = ConnectionFolder(name: "other", activation: ";dev")
        let namespace = KeywordNamespace(snippets: snippets(devops), connections: ConnectionLibrary(folders: [folder, custom]))
        #expect(namespace.effectiveActivation(ofFolder: folder.id) == (nil, "“;dev” would hide the snippet “;devops”"))
        // Only a derived string yields; a custom one stands.
        #expect(namespace.effectiveActivation(ofFolder: custom.id) == (";dev", nil))

        let d = Snippet(name: "D", keyword: ";d", text: "x")
        let shorter = KeywordNamespace(snippets: snippets(d), connections: ConnectionLibrary(folders: [folder]))
        #expect(shorter.effectiveActivation(ofFolder: folder.id) == (";dev", nil))
    }

    /// Seeded ";dev" would fire before ";devbox" could be finished, whoever owns ";devbox".
    @Test func derivedYieldsToLongerConnectionAndFolderStrings() {
        let devbox = Connection(name: "devbox", host: "h", activation: ";devbox")
        let dev = ConnectionFolder(name: "dev"), other = ConnectionFolder(name: "other", connections: [devbox])
        let byConnection = KeywordNamespace(snippets: .empty, connections: ConnectionLibrary(folders: [dev, other]))
        #expect(byConnection.effectiveActivation(ofFolder: dev.id) == (nil, "“;dev” would hide “;devbox”, used by connection “devbox”"))

        let tools = ConnectionFolder(name: "tools", activation: ";devtools")
        let byFolder = KeywordNamespace(snippets: .empty, connections: ConnectionLibrary(folders: [dev, tools]))
        #expect(byFolder.effectiveActivation(ofFolder: dev.id) == (nil, "“;dev” would hide “;devtools”, used by folder “tools”"))
        #expect(byFolder.effectiveActivation(ofFolder: tools.id) == (";devtools", nil))

        // Shorter strings and the empty "none" hide nothing.
        let short = ConnectionFolder(name: "x", activation: ";d", connections: [Connection(name: "c", host: "h", activation: ";de")])
        let quiet = ConnectionFolder(name: "q", activation: "")
        let shorter = KeywordNamespace(snippets: .empty, connections: ConnectionLibrary(folders: [dev, short, quiet]))
        #expect(shorter.effectiveActivation(ofFolder: dev.id) == (";dev", nil))
    }

    @Test func problemMessages() {
        let namespace = KeywordNamespace(snippets: snippets(signature), connections: ConnectionLibrary(folders: [dev]))

        #expect(namespace.problem("", for: nil) == "Keyword can't be empty")
        #expect(namespace.problem(";a b", for: .folder(Self.devID)) == "Keywords can't contain spaces or tabs")
        #expect(namespace.problem(String(repeating: "a", count: 129), for: nil) == "Keywords can be at most 128 characters")

        #expect(namespace.problem(";dev", for: nil) == "“;dev” is already used by folder “dev”")
        #expect(namespace.problem(";aws", for: nil) == "“;aws” is already used by connection “aws”")
        #expect(namespace.problem(";sig", for: .folder(Self.devID)) == "“;sig” is already used by “Signature”")
        #expect(namespace.problem(";sig", for: .connection(aws.id)) == "“;sig” is already used by “Signature”")
        #expect(namespace.problem(";dev", for: .snippet(signature.id)) == "“;dev” is already used by folder “dev”")
        #expect(namespace.problem(";aws", for: .snippet(signature.id)) == "“;aws” is already used by connection “aws”")

        #expect(namespace.problem(";dev", for: .folder(Self.devID)) == nil)
        #expect(namespace.problem(";aws", for: .connection(aws.id)) == nil)
        #expect(namespace.problem(";sig", for: .snippet(signature.id)) == nil)
        #expect(namespace.problem(";new", for: nil) == nil)
    }

    @Test func crossFileDuplicatesTriggerNothing() {
        let x = Snippet(name: "X", keyword: ";x", text: "x")
        let folder = ConnectionFolder(name: "f", activation: "", connections: [
            Connection(name: "one", host: "h", activation: ";x"),
            Connection(name: "two", host: "h", activation: ";y"),
            Connection(name: "three", host: "h", activation: ";y"),
        ])
        let namespace = KeywordNamespace(snippets: snippets(x), connections: ConnectionLibrary(folders: [folder]))

        #expect(namespace.crossFileDuplicates == [";x"])
        #expect(namespace.activations[";x"] == nil)
        // A duplicate within connections.yaml triggers nothing either, but isn't cross-file.
        #expect(namespace.activations[";y"] == nil)
    }

    @Test func activationsMap() {
        let quiet = ConnectionFolder(name: "quiet", activation: "", connections: [Connection(name: "bare", host: "h")])
        let prod = ConnectionFolder(name: "prod", activation: ";p", folders: [quiet])
        let namespace = KeywordNamespace(snippets: snippets(signature), connections: ConnectionLibrary(folders: [dev, prod]))

        #expect(namespace.activations == [
            ";dev": .folder(Self.devID),
            ";aws": .connection(aws.id),
            ";p": .folder(prod.id),
        ])
        #expect(namespace.crossFileDuplicates.isEmpty)
    }
}

/// Typing `;db` fires a loose `;d` at its second key, so `;db` never works.
@Test func aStringThatStartsAnotherIsNoted() {
    let snippet = Snippet(name: "Date", keyword: ";d", matching: .loose, text: "x")
    let connection = Connection(name: "DB", host: "h", activation: ";db")
    let namespace = KeywordNamespace(
        snippets: SnippetLibrary(groups: [SnippetGroup(name: "g", snippets: [snippet])]),
        connections: ConnectionLibrary(folders: [ConnectionFolder(name: "f", activation: "", connections: [connection])]))
    #expect(namespace.hidingNote(";db", for: .connection(connection.id)) == "“;d” (the snippet “Date”) fires first, so typing “;db” won't work.")
    #expect(namespace.hidingNote(";d", for: .snippet(snippet.id)) == "Typing “;db” (connection “DB”) will fire “;d” first, so it won't work.")
    #expect(namespace.hidingNote(";x", for: nil) == nil)
    #expect(namespace.problem(";db", for: .connection(connection.id)) == nil) // a note, never a refusal
}

/// A strict keyword waits for a space or punctuation, so a longer string typed past it still works.
@Test func aStrictKeywordHidesNothing() {
    let short = Snippet(name: "Date", keyword: ";d", matching: .strict, text: "x")
    let long = Snippet(name: "Debug", keyword: ";db", text: "y")
    let connection = Connection(name: "DB", host: "h", activation: ";dbx")
    let snippets = SnippetLibrary(groups: [SnippetGroup(name: "g", snippets: [short, long])])
    let connections = ConnectionLibrary(folders: [ConnectionFolder(name: "f", activation: "", connections: [connection])])
    let namespace = KeywordNamespace(snippets: snippets, connections: connections, defaultMatching: .strict)
    #expect(namespace.hidingNote(";d", for: .snippet(short.id)) == nil)
    #expect(namespace.hidingNote(";db", for: .snippet(long.id)) == nil)
    #expect(namespace.hidingNote(";dbx", for: .connection(connection.id)) == nil)
    // With a loose default, `;db` (no mode of its own) fires before `;dbx` is typed.
    let loose = KeywordNamespace(snippets: snippets, connections: connections)
    #expect(loose.hidingNote(";dbx", for: .connection(connection.id)) == "“;db” (the snippet “Debug”) fires first, so typing “;dbx” won't work.")
}

/// A connection's string fires at once, so a strict snippet it starts is never reached.
@Test func anActivationStillHidesALongerStrictKeyword() {
    let snippet = Snippet(name: "Debug", keyword: ";db", text: "y")
    let connection = Connection(name: "D", host: "h", activation: ";d")
    let namespace = KeywordNamespace(
        snippets: SnippetLibrary(groups: [SnippetGroup(name: "g", snippets: [snippet])]),
        connections: ConnectionLibrary(folders: [ConnectionFolder(name: "f", activation: "", connections: [connection])]))
    #expect(namespace.hidingNote(";db", for: .snippet(snippet.id)) == "“;d” (connection “D”) fires first, so typing “;db” won't work.")
}
